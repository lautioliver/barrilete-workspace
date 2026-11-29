#!/usr/bin/env bash
# Hooks de Claude Code del supervisor (#39, #37; ADR-003 "Claude Code"): la marca de sesión que escriben
# SessionStart y SessionEnd (scripts/agents/session_mark.py) y el freno del subagente implementador
# (scripts/agents/implementer_guard.py), con la orden tal como la registra .claude/settings.json.
# Todo corre en carpetas temporales (XDG_STATE_HOME y HOME propios, un estado nuevo por caso); el proceso
# "agente" de cada marca es el propio driver (el PPID del hook), sin lanzar procesos ni agentes.
set -u
HERE="$(cd "$(dirname "$0")" && pwd)"; ROOT="$(dirname "$HERE")"
# shellcheck disable=SC1091  # tap.sh se carga en tiempo de ejecución
. "$ROOT/scripts/agents/tap.sh"
tap_begin "tests/test_claude_code_hooks.sh"
TMP=$(mktemp -d); TMP=$(cd "$TMP" && pwd -P)
# shellcheck disable=SC2016  # se expande al salir, no ahora
tap_at_exit 'rm -rf "$TMP"'
export PYTHONPYCACHEPREFIX="$TMP/pycache" CH_ROOT="$ROOT" CH_TMP="$TMP"
out=""                                  # lo asigna tap_run

cat >"$TMP/drv.py" <<'PY'
import json, os, stat, subprocess, sys, tempfile, time
ROOT, TMP = os.environ["CH_ROOT"], os.environ["CH_TMP"]
sys.path.insert(0, os.path.join(ROOT, "lib"))
STATE = tempfile.mkdtemp(dir=TMP)               # un estado nuevo por corrida del driver
os.environ["XDG_STATE_HOME"] = STATE
import supervisor as sv, harness_marks as hm, harness_claude_code as cc
R, L, L2 = ("11111111-1111-4111-8111-11111111111%d" % i for i in (1, 2, 3))
ME = os.getpid()
SESS = os.path.join(STATE, "bk", "supervisor", "sessions")
SETTINGS = json.load(open(os.path.join(ROOT, ".claude", "settings.json")))

def registered(event, matcher=None):
    """La orden que .claude/settings.json registra para el evento y la herramienta, o None."""
    for entry in SETTINGS.get("hooks", {}).get(event, []):
        if matcher is None or matcher in entry.get("matcher", "").split("|"):
            for h in entry["hooks"]:
                if ("session_mark.py" in h["command"]) if event != "PreToolUse" else ("implementer_guard.py" in h["command"]):
                    return h["command"]
    return None

def run(event, payload, env=None, raw=None, matcher=None):
    """Corre el hook como Claude Code: la orden registrada con sh -c, con el driver de padre."""
    cmd = registered(event, matcher)
    if cmd is None:
        return subprocess.CompletedProcess([], 99, "", "sin registro")
    e = {"PATH": "/usr/bin:/bin:/usr/local/bin:/opt/homebrew/bin", "HOME": TMP, "XDG_STATE_HOME": STATE,
         "PYTHONPYCACHEPREFIX": os.path.join(TMP, "pycache"), "CLAUDE_PROJECT_DIR": ROOT}
    e.update(env or {})
    data = raw if raw is not None else json.dumps(payload)
    return subprocess.run(["sh", "-c", cmd], input=data, env=e, capture_output=True, text=True, timeout=60, cwd=ROOT)

def start(sid, env=None, source="startup"):
    return run("SessionStart", {"session_id": sid, "hook_event_name": "SessionStart", "source": source},
               env if env is not None else {"BK_RUN_ID": R, "BK_LEASE_ID": L})

def end(sid, env=None):
    return run("SessionEnd", {"session_id": sid, "hook_event_name": "SessionEnd", "reason": "other"},
               env if env is not None else {"BK_RUN_ID": R, "BK_LEASE_ID": L})

def files():
    return sorted(os.listdir(SESS)) if os.path.isdir(SESS) else []

def mark(sid):
    return hm.read_mark("claude-code", sid)

def write_mark(sid, **over):
    os.makedirs(SESS, exist_ok=True)
    m = {"schema": 1, "harness": "claude-code", "session_id": sid, "pid": ME,
         "process_start": sv.process_start_time(ME), "started_at": "2026-11-28T05:00:00Z", "ended_at": None,
         "run_id": R, "lease_id": L}
    m.update(over)
    json.dump(m, open(os.path.join(SESS, "claude-code-%s.json" % sid), "w"))

scenario, what = sys.argv[1], sys.argv[2]
f = {}
if scenario == "start":
    r = start("s-1")
    m = mark("s-1")
    f = {"rc": r.returncode, "stdout": r.stdout, "stderr": r.stderr, "mark": m is not None,
         "pid": m and m["pid"] == ME, "start": m and m["process_start"] == sv.process_start_time(ME),
         "ids": m and (m["run_id"], m["lease_id"]) == (R, L), "ended": m and m["ended_at"] is None,
         "harness": m and m["harness"] == "claude-code" and m["schema"] == 1,
         "started_at": m and sv.parse_time(m["started_at"]) is not None,
         "file_mode": oct(stat.S_IMODE(os.stat(os.path.join(SESS, "claude-code-s-1.json")).st_mode)) if m else None,
         "dir_mode": oct(stat.S_IMODE(os.stat(SESS).st_mode)) if m else None,
         "link": cc.ClaudeCodeAdapter().link_mark(R, L) == (ME, sv.process_start_time(ME), "s-1"),
         "state": cc.ClaudeCodeAdapter().session_state("s-1"),
         "tmpfiles": [n for n in files() if not n.endswith(".json")]}
elif scenario == "start-env":      # what: bad | none
    env = {"BK_RUN_ID": "x/../y", "BK_LEASE_ID": ""} if sys.argv[2] == "bad" else {}
    r = start("s-1", env=env)
    m = mark("s-1")
    f = {"bad": m and (m["run_id"], m["lease_id"]) == (None, None), "none": m and (m["run_id"], m["lease_id"]) == (None, None)}
elif scenario == "start-badsid":   # what: files
    for sid in ("../x", "x/../y", "", "a b", "a" * 200):
        start(sid)
    run("SessionStart", {"session_id": 7, "hook_event_name": "SessionStart"})
    f = {"files": files()}
elif scenario == "start-twice":
    start("s-1"); first = (mark("s-1") or {}).get("started_at")
    time.sleep(1.2)
    start("s-1")
    f = {"kept": first is not None and (mark("s-1") or {}).get("started_at") == first}
elif scenario == "start-stale":
    write_mark("s-1", pid=ME + 100000, process_start="Mon Jan  1 00:00:00 2001")
    start("s-1")
    m = mark("s-1")
    f = {"replaced": m and m["pid"] == ME}
elif scenario == "end":
    start("s-1"); r = end("s-1"); m = mark("s-1")
    f = {"rc": r.returncode, "stdout": r.stdout, "mark": m is not None, "ended": m and m["ended_at"] is not None,
         "order": m and sv.parse_time(m["ended_at"]) >= sv.parse_time(m["started_at"]),
         "same": m and m["pid"] == ME and (m["run_id"], m["lease_id"]) == (R, L),
         "state": cc.ClaudeCodeAdapter().session_state("s-1"), "link": cc.ClaudeCodeAdapter().link_mark(R, L)}
elif scenario == "end-future":     # reloj atrasado: la marca nació "en el futuro"
    write_mark("s-1", started_at="2099-01-01T00:00:00Z")
    end("s-1")
    m = mark("s-1")
    f = {"ok": m is not None and m["ended_at"] == "2099-01-01T00:00:00Z"}
elif scenario == "start-predir":   # sessions ya existe y está abierta
    os.makedirs(SESS, mode=0o755); os.chmod(SESS, 0o755)
    start("s-1")
    f = {"dir_mode": oct(stat.S_IMODE(os.stat(SESS).st_mode))}
elif scenario == "end-nomark":
    r = end("s-1")
    f = {"files": files(), "rc": r.returncode}
elif scenario == "end-twice":
    start("s-1"); end("s-1"); first = (mark("s-1") or {}).get("ended_at")
    time.sleep(1.2)
    end("s-1")
    f = {"kept": first is not None and (mark("s-1") or {}).get("ended_at") == first}
elif scenario == "end-other":      # la marca es de otra hora de inicio del mismo PID
    write_mark("s-1", process_start="Mon Jan  1 00:00:00 2001")
    r = end("s-1")
    f = {"untouched": json.load(open(os.path.join(SESS, "claude-code-s-1.json")))["ended_at"] is None and r.returncode == 0, "rc": r.returncode}
elif scenario == "garbage":
    res = []
    for raw in ("", "no es json", "[]", "null", '{"hook_event_name":"Otro","session_id":"s-1"}',
                '{"session_id":"s-1"}', '{"hook_event_name":"SessionStart"}'):
        for event in ("SessionStart", "SessionEnd"):
            r = run(event, None, raw=raw)
            res.append((r.returncode, r.stdout))
    f = {"all0": all(rc == 0 and out == "" for rc, out in res), "files": files()}
elif scenario == "clear":          # SessionEnd de la vieja y SessionStart de la nueva: no se enlaza (ADR-003)
    start("s-old"); end("s-old"); start("s-new", source="clear")
    f = {"link": cc.ClaudeCodeAdapter().link_mark(R, L)}
elif scenario == "registration":   # what: start | end | pretool | intact
    f = {"start": registered("SessionStart") is not None, "end": registered("SessionEnd") is not None,
         "pretool": registered("PreToolUse", "Agent") is not None,
         "exec": all(c and "exec python3" in c for c in (registered("SessionStart"), registered("SessionEnd"),
                                                         registered("PreToolUse", "Agent"))),
         "intact": all(any(k in json.dumps(SETTINGS["hooks"].get(ev, [])) for k in keys) for ev, keys in
                       {"PreToolUse": ["guardrails.py", "land.py"], "PostToolUse": ["land.py", "task_events.py"],
                        "SessionStart": ["task_events.py"], "Stop": ["task_events.py"]}.items())}
elif scenario == "guard":          # guard <what=rc> <subagent_type> <supervisado: si|no> [tool_name]
    sub, sup = sys.argv[3], sys.argv[4]
    tool = sys.argv[5] if len(sys.argv) > 5 else "Agent"
    env = {"BK_RUN_ID": R, "BK_LEASE_ID": L} if sup == "si" else {}
    r = run("PreToolUse", {"hook_event_name": "PreToolUse", "tool_name": tool,
                           "tool_input": {"subagent_type": sub, "prompt": "x"}}, env=env, matcher="Agent")
    f = {"rc": r.returncode, "msg": "implementer" in r.stderr and "bk" in r.stderr, "stdout": r.stdout}
elif scenario == "guard-raw":
    r = run("PreToolUse", None, raw=sys.argv[3], matcher="Agent", env={"BK_RUN_ID": R, "BK_LEASE_ID": L})
    f = {"rc": r.returncode}
print(json.dumps(f[what]) if what in f else "sin-clave")
PY
export CH_DRV="$TMP/drv.py"
# es <esperado> <descripción> <escenario> <clave> [args]: corre el driver y compara su salida.
es() {
  local want="$1" d="$2" r=1; shift 2
  tap_run out 0 python3 "$CH_DRV" "$@"
  if [ "$out" = "$want" ]; then r=0; fi
  tap_check "$r" "$d" "$out"
}

# 1. La orden registrada en .claude/settings.json.
es true "SessionStart tiene la orden registrada" registration start
es true "SessionEnd tiene la orden registrada" registration end
es true "PreToolUse con matcher Agent tiene la orden registrada" registration pretool
es true "las tres órdenes usan exec python3 (el PPID del hook es el proceso claude)" registration exec
es true "los hooks que ya estaban (guardrails, land, task_events) siguen registrados" registration intact

# 2. SessionStart escribe la marca (contrato de ADR-003).
es 0 "SessionStart sale con 0" start rc
es '""' "SessionStart no imprime nada" start stdout
es true "SessionStart escribe una marca que el lector común acepta" start mark
es true "la marca lleva el PID del proceso que corre el hook (el PPID)" start pid
es true "la marca lleva la hora de inicio de ps de ese PID" start start
es true "la marca lleva BK_RUN_ID y BK_LEASE_ID válidos" start ids
es true "la marca nace sin ended_at" start ended
es true "la marca es schema 1 de claude-code" start harness
es '"0o600"' "la marca es privada (0600)" start file_mode
es '"0o700"' "la carpeta sessions es privada (0700)" start dir_mode
es '[]' "no quedan archivos temporales en sessions" start tmpfiles
es true "link_mark enlaza esa marca al lease (integración con el lector común)" start link
es '"alive"' "session_state de esa sesión es alive" start state
es true "un BK_RUN_ID o BK_LEASE_ID inválido se escribe null" start-env bad
es true "sin BK_RUN_ID ni BK_LEASE_ID (sesión que no lanzó bk) se escribe null" start-env none
es '[]' "un session_id que no pasa SESSION_ID no escribe marca" start-badsid files
es '"0o700"' "una carpeta sessions que ya existía abierta (0755) queda en 0700" start-predir dir_mode
es true "un segundo SessionStart del mismo proceso y sesión conserva started_at" start-twice kept
es true "una marca vieja de otro proceso con ese session_id se reemplaza" start-stale replaced

# 3. SessionEnd completa ended_at y nada más.
es 0 "SessionEnd sale con 0" end rc
es '""' "SessionEnd no imprime nada" end stdout
es true "SessionEnd deja una marca válida con ended_at" end ended
es true "ended_at no es anterior a started_at" end order
es true "SessionEnd no cambia PID, run_id ni lease_id" end same
es '"unknown"' "SessionEnd con el proceso vivo: session_state es unknown (no se libera)" end state
es null "una marca terminada ya no se enlaza" end link
es '[]' "SessionEnd sin marca previa no crea una" end-nomark files
es true "SessionEnd con started_at en el futuro (reloj atrasado): ended_at no queda antes y la marca sigue válida" end-future ok
es true "un segundo SessionEnd conserva el primer ended_at" end-twice kept
es true "SessionEnd con una marca de otra hora de inicio no la toca" end-other untouched
es null "/clear: SessionEnd de la vieja y SessionStart de la nueva no se enlaza" clear link

# 4. Entrada hostil: el hook nunca bloquea ni escribe.
es true "entrada vacía, no JSON, de otro tipo o sin campos: sale con 0, sin salida" garbage all0
es '[]' "esas entradas no escriben ninguna marca" garbage files

# 5. Freno del subagente implementador (ADR-003: un implementador es un proceso de bk, nunca un subagente).
es 2 "implementer dentro de una sesión supervisada: se frena" guard rc implementer si
es 2 "implementer-light dentro de una sesión supervisada: se frena" guard rc implementer-light si
es 2 "el nombre se compara sin espacios ni mayúsculas" guard rc " Implementer " si
es 2 "la herramienta también puede llamarse Task" guard rc implementer si Task
es true "el aviso nombra el implementador y manda a bk" guard msg implementer si
es 0 "reviewer dentro de una sesión supervisada: pasa" guard rc reviewer si
es 0 "Explore y general-purpose pasan" guard rc general-purpose si
es 0 "implementer fuera de una sesión supervisada (hoy /orchestrate lo lanza como sub): pasa" guard rc implementer no
es 0 "otra herramienta con subagent_type implementer: pasa" guard rc implementer si Bash
es 0 "entrada que no es JSON: pasa (no hay nada que frenar)" guard-raw rc "no es json"
es 0 "entrada vacía: pasa" guard-raw rc ""

tap_done
