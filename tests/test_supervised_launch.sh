#!/usr/bin/env bash
# El lanzamiento supervisado usa un agente falso y estado temporal.
set -u
HERE="$(cd "$(dirname "$0")" && pwd)"
ROOT="$(dirname "$HERE")"
# shellcheck source=/dev/null
. "$ROOT/scripts/agents/tap.sh"
tap_begin "tests/test_supervised_launch.sh"
TMP=$(mktemp -d)
# shellcheck disable=SC2016  # se expande al salir
tap_at_exit 'rm -rf "$TMP"'
export XDG_STATE_HOME="$TMP/state" BK_TEST_LIB="$ROOT/lib"
export PYTHONPYCACHEPREFIX="$TMP/pycache"
export HOME="$TMP/home" BK_FORCE=1 BK_BOT=0
mkdir -p "$HOME"

cat >"$TMP/probe.py" <<'PY'
import concurrent.futures
import json
import os
from pathlib import Path
import subprocess
import sys
import uuid

case = sys.argv[1]
os.environ["XDG_STATE_HOME"] += "/" + case
sys.path.insert(0, os.environ["BK_TEST_LIB"])
import supervisor as sv
import supervisor_launch as launcher
tmp = Path(os.environ["XDG_STATE_HOME"])
rid, lid, tid = (str(uuid.uuid4()) for _ in range(3))
main, child = (str(uuid.uuid4()) for _ in range(2))
stamp = "Mon Jan  1 00:00:00 2024"
assignment = {"task_id": tid, "lease_id": lid, "resource_kind": "issue", "resource_number": 42,
              "task_type": "feature", "area": "agents", "priority": "normal", "critical": False,
              "risk_flags": [], "provider": "agy", "model_id": "fake-model", "harness": "agy",
              "role": "implementer", "worktree": str(tmp)}
plan = {"schema": sv.PLAN_SCHEMA, "run_id": rid, "assignments": [assignment]}
sv.propose(plan)
if case != "pending":
    with sv.locked(write=True):
        state = sv.read_state()
        record = sv.plan_record(state, rid)
        record["approved_at"] = sv.iso()
        sv.reserve(record)
        sv.write_state(state)
launcher.LAUNCH_ENABLED = case != "closed"
if case != "no-adapter":
    sv.HARNESS_ADAPTERS["agy"] = launcher.agy_adapter()

def process_start(pid):
    try:
        os.kill(pid, 0)  # consulta del lanzador o de su propio hijo de prueba
    except ProcessLookupError:
        return None
    return stamp

sv.process_start_time = process_start
if "agy" in sv.HARNESS_ADAPTERS:
    sv.HARNESS_ADAPTERS["agy"].process_info = lambda pid: (stamp, "agy") if process_start(pid) else None

fake_worker = """
import json, os, sys, time
from pathlib import Path
mode, model, main, child, stamp, folder = sys.argv[1:]
if mode != 'no-init':
    print(json.dumps(dict(event='init', conversation_id=main)), flush=True)
    sid = child if mode == 'child-only' else main
    mark = dict(schema=1, harness='agy', session_id=sid, pid=os.getpid(), process_start=stamp,
                started_at='2024-01-01T00:00:00Z', ended_at=None,
                run_id=os.environ['BK_RUN_ID'], lease_id=os.environ['BK_LEASE_ID'])
    dest = Path(folder, 'agy-' + sid + '.json')
    tmp = dest.with_suffix('.tmp')
    tmp.write_text(json.dumps(mark))
    tmp.replace(dest)
    time.sleep(0.3)
"""

spawned = 0
heartbeats = 0
original_heartbeat = sv.heartbeat_lease
def heartbeat(*args):
    global heartbeats
    heartbeats += 1
    return original_heartbeat(*args)
sv.heartbeat_lease = heartbeat

def spawn(approved, env, prompt):
    global spawned
    assert approved["model_id"] == "fake-model" and approved["provider"] == "agy"
    assert env["BK_RUN_ID"] == rid and env["BK_LEASE_ID"] == lid
    spawned += 1
    folder = Path(sv.STORE_DIR, "sessions")
    folder.mkdir(exist_ok=True)
    return subprocess.Popen([sys.executable, "-c", fake_worker, case, approved["model_id"],
                             main, child, stamp, str(folder)], env=env,
                            text=True, stdout=subprocess.PIPE)

def run():
    number = 41 if case == "wrong-issue" else 42
    return launcher.launch(rid, lid, number, "implementer", str(tmp), "prompt de prueba", spawn=spawn,
                           heartbeat_seconds=0.02, mark_timeout=0.1)

def lease():
    return sv.plan_record(sv.read_state(), rid).get("leases", {}).get(lid, {})

try:
    if case == "race":
        def claim():
            try:
                launcher.claim(rid, lid, 42, "implementer", str(tmp))
            except ValueError:
                return "deny"
            return "claim"
        with concurrent.futures.ThreadPoolExecutor(2) as pool:
            results = sorted(pool.map(lambda _: claim(), range(2)))
        assert results == ["claim", "deny"]
        record = sv.plan_record(sv.read_state(), rid)
        try:
            sv.require_unstarted(record)
        except ValueError:
            assert sv.reserved_implementers(sv.read_state()) == 1
            print("one claim, cancel denied")
    elif case == "success":
        result = run()
        assert result["status"] == "completed" and heartbeats > 0
        assert lease()["session_id"] == main and spawned == 1
        assert sv.reserved_implementers(sv.read_state()) == 0
        print("linked, heartbeat, completed")
    else:
        try:
            run()
        except ValueError:
            if case in ("no-init", "child-only"):
                assert spawned == 1 and lease()["status"] == "reserved"
                assert sv.reserved_implementers(sv.read_state()) == 1
                assert sv.reconcile(dry_run=True)["needs_human"] == [{"run_id": rid, "lease_id": lid}]
                print("reserved, needs_human")
            else:
                assert spawned == 0 and "launch" not in lease()
                print("did not launch or claim")
finally:
    if sv.HARNESS_ADAPTERS:
        sv.HARNESS_ADAPTERS.clear()
PY

bk() { BK_BACKEND=tmux "$ROOT/bin/bk" "$@"; }
rc=0; salida=$(trap - ERR; bk --dry-run run 42 --supervised run-fixture lease-fixture 2>&1) || rc=$?
tap_no_traceback "$salida"
r=1
if [ "$rc" = 2 ] && [[ "$salida" == *"lanzamiento supervisado está cerrado"* ]] &&
    [ ! -e "$XDG_STATE_HOME/bk/supervisor" ]; then
    r=0
fi
tap_check "$r" "bk run supervisado respeta la barrera antes de preparar o reclamar" "$salida"

out=""
probe() { tap_run out 0 python3 "$TMP/probe.py" "$1"; }
iguales() { r=1; if [ "$out" = "$1" ]; then r=0; fi; }
probe wrong-issue; iguales "did not launch or claim"
tap_check "$r" "un issue distinto del aprobado no reclama ni lanza" "$out"
probe no-adapter; iguales "did not launch or claim"
tap_check "$r" "sin adaptador no reclama ni lanza" "$out"
probe pending; iguales "did not launch or claim"
tap_check "$r" "un plan todavía pendiente no reclama ni lanza" "$out"
probe closed; iguales "did not launch or claim"
tap_check "$r" "la barrera de activación cerrada no reclama ni lanza" "$out"
probe race; iguales "one claim, cancel denied"
tap_check "$r" "solo un lanzador reclama y cancel no libera en medio del arranque" "$out"
probe no-init; iguales "reserved, needs_human"
tap_check "$r" "sin init queda reserved y pide intervención" "$out"
probe child-only; iguales "reserved, needs_human"
tap_check "$r" "una marca hija no enlaza el lease de la sesión principal" "$out"
probe success; iguales "linked, heartbeat, completed"
tap_check "$r" "el proceso falso enlaza su init, renueva heartbeat y termina con salida verificada" "$out"
# _states es el comando que una máquina remota usa para consultar bk en Herdr.
mkdir -p "$HOME/.cache/sketchybar/agents" "$XDG_STATE_HOME/bk/supervisor"
printf '%s\n' '{"pane":"t9","state":"working","ts":1}' >"$HOME/.cache/sketchybar/agents/estado.json"
printf '%s\n' '{"pane":"t-supervisor","state":"reserved","ts":2}' >"$XDG_STATE_HOME/bk/supervisor/state.json"
printf '%s\n' '{"pane":"t-evento","state":"lease.started","ts":3}' >"$XDG_STATE_HOME/bk/supervisor/events.jsonl"
estados=$(bk _states)
jq -e 'length == 1 and .[0].pane == "t9" and .[0].state == "working"' <<<"$estados" >/dev/null
tap_check $? "bk _states comparte el estado de agentes y deja el bus y los leases en su máquina" "$estados"

tap_done
