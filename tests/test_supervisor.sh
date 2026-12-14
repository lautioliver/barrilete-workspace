#!/usr/bin/env bash
# bk supervisor: reservas, cola y ciclo de leases con un adaptador de harness falso (ADR-003).
# El estado va a un XDG_STATE_HOME temporal; los procesos de los leases son `sleep` propios del test.
# No lanza agentes ni toca ~/.local/state real.
set -u
export BK_BACKEND=tmux   # su backend, no el de por defecto (lib/checks.sh corre con BK_TEST_STRICT=1, #150)
HERE="$(cd "$(dirname "$0")" && pwd)"; ROOT="$(dirname "$HERE")"
# shellcheck disable=SC1091  # tap.sh se carga en tiempo de ejecución
. "$ROOT/scripts/agents/tap.sh"
tap_begin "tests/test_supervisor.sh"
TMP=$(mktemp -d)
PIDS=()
cleanup() { for p in "${PIDS[@]:-}"; do if [ -n "$p" ]; then kill "$p" 2>/dev/null || true; fi; done; rm -rf "$TMP"; }
tap_at_exit cleanup
got=""; out=""                          # los asigna cada caso y tap_run

export XDG_STATE_HOME="$TMP/state"
export PYTHONPYCACHEPREFIX="$TMP/pycache"
SESSIONS="$TMP/sessions"; mkdir -p "$SESSIONS"
STORE="$XDG_STATE_HOME/bk/supervisor"

# Driver: importa lib/supervisor.py con el estado temporal, registra el adaptador falso si SV_ADAPTER=1,
# corre el reloj SV_OFFSET segundos y contesta las confirmaciones humanas (las prueba otra capa: human_cli).
cat >"$TMP/sv.py" <<'PY'
import builtins, json, os, sys, uuid
from datetime import timedelta
sys.path.insert(0, os.environ["SV_LIB"])
import supervisor as sv

SESS = os.environ["SV_SESSIONS"]

class FakeAdapter:
    def session_state(self, session_id):
        try:
            value = open(os.path.join(SESS, session_id)).read().strip()
        except FileNotFoundError:
            return "absent"
        if value == "raise":
            raise RuntimeError("adaptador roto")
        return value

if os.environ.get("SV_ADAPTER") == "1":
    sv.HARNESS_ADAPTERS["claude-code"] = FakeAdapter()
offset = int(os.environ.get("SV_OFFSET", "0"))
real_now = sv.now
sv.now = lambda: real_now() + timedelta(seconds=offset)
sv.require_terminal = lambda action: None
if not os.environ.get("SV_REAL_HUMAN"):    # el control del árbol de procesos se prueba aparte (SV_REAL_HUMAN=1)
    sv.require_human = lambda action, run_id: None
if os.environ.get("SV_SLOW"):        # agranda la ventana entre leer y escribir el estado
    import time
    real_write = sv.write_state
    sv.write_state = lambda state: (time.sleep(float(os.environ["SV_SLOW"])), real_write(state))[1]
if os.environ.get("SV_GO"):          # barrera: todos los procesos arrancan juntos
    import time
    while not os.path.exists(os.environ["SV_GO"]):
        time.sleep(0.002)

def rid(name): return str(uuid.uuid5(uuid.NAMESPACE_URL, "run/" + name))
def lid(name, i): return str(uuid.uuid5(uuid.NAMESPACE_URL, f"lease/{name}/{i}"))
def tid(name, i): return str(uuid.uuid5(uuid.NAMESPACE_URL, f"task/{name}/{i}"))

cmd, args = sys.argv[1], sys.argv[2:]
try:
    if cmd == "propose":            # propose <run> role:kind:num:priority ...
        name, specs = args[0], args[1:]
        assignments = []
        for i, spec in enumerate(specs):
            role, kind, num, prio = spec.split(":")
            assignments.append({"task_id": tid(name, i), "lease_id": lid(name, i), "resource_kind": kind,
                                "resource_number": int(num), "task_type": "feature", "area": "cli",
                                "priority": prio, "critical": False, "risk_flags": [], "provider": "claude",
                                "model_id": "claude-sonnet-5-5", "harness": "claude-code", "role": role,
                                "worktree": "/tmp/wt-" + name})
        print(sv.propose({"schema": sv.PLAN_SCHEMA, "run_id": rid(name), "assignments": assignments})["status"])
    elif cmd in ("approve", "cancel"):
        word = "APROBAR" if cmd == "approve" else "CANCELAR"
        builtins.input = lambda prompt: f"{word} {rid(args[0])}"
        sys.stdout = open(os.devnull, "w")     # display_plan
        result = getattr(sv, cmd)(rid(args[0]))
        sys.stdout = sys.__stdout__
        print(result["status"])
    elif cmd == "pstart":
        print(sv.process_start_time(int(args[0])))
    elif cmd == "start":             # start <run> <i> <pid> <session> [process_start]
        start = args[4] if len(args) > 4 else sv.process_start_time(int(args[2]))
        print(sv.start_lease(rid(args[0]), lid(args[0], int(args[1])), int(args[2]), start, args[3])["status"])
    elif cmd == "heartbeat":         # heartbeat <run> <i> <pid> <session>
        start = sv.process_start_time(int(args[2])) or "gone"
        print(sv.heartbeat_lease(rid(args[0]), lid(args[0], int(args[1])), int(args[2]), start, args[3])["status"])
    elif cmd == "finish":
        print(sv.finish_lease(rid(args[0]), lid(args[0], int(args[1])))["status"])
    elif cmd == "reconcile":
        r = sv.reconcile(dry_run=bool(args))
        print(f"stale={len(r['stale'])} released={len(r['released'])} human={len(r['needs_human'])}")
    elif cmd == "lease":
        with sv.locked():
            rec = sv.plan_record(sv.read_state(), rid(args[0]))
        print(rec["leases"][lid(args[0], int(args[1]))]["status"])
    elif cmd == "field":             # field <run> <i> <campo>
        with sv.locked():
            rec = sv.plan_record(sv.read_state(), rid(args[0]))
        print(rec["leases"][lid(args[0], int(args[1]))][args[2]])
    elif cmd == "plan":
        with sv.locked():
            print(sv.plan_record(sv.read_state(), rid(args[0]))["status"])
    elif cmd == "plans":             # plans <estado>: cuántos planes hay en ese estado
        with sv.locked():
            print(sum(r["status"] == args[0] for r in sv.read_state()["plans"]))
    elif cmd == "slots":
        print(sv.status()["reserved_implementers"])
    elif cmd == "events":
        kinds = [e["kind"] for e in sv.event_rows()]
        print(kinds.count(args[0]))
    elif cmd == "legacy":            # quita los leases de un plan reservado, como un estado viejo
        state = json.load(open(sv.STATE))
        for rec in state["plans"]:
            if rec["plan"]["run_id"] == rid(args[0]):
                del rec["leases"]
        json.dump(state, open(sv.STATE, "w"))
        print("ok")
except ValueError as exc:
    sys.stdout = sys.__stdout__
    print("error: " + str(exc))
PY
sv()  { SV_LIB="$ROOT/lib" SV_SESSIONS="$SESSIONS" SV_ADAPTER="${ADAPTER:-1}" SV_OFFSET="${OFFSET:-0}" python3 "$TMP/sv.py" "$@"; }
# race <dir> <comando...> ;: corre cada comando (separados por ';') en paralelo detrás de una barrera,
# con la escritura del estado demorada; deja la salida de cada uno en <dir>/<n>.
race() {
  local dir=$1 i=0 args=() pids=(); shift; mkdir -p "$dir"
  for word in "$@" ";"; do
    if [ "$word" = ";" ]; then
      SV_GO="$dir/go" SV_SLOW=0.15 sv "${args[@]}" >"$dir/$i" 2>&1 & pids+=("$!")
      i=$((i+1)); args=()
    else args+=("$word"); fi
  done
  sleep 0.5; : >"$dir/go"
  for p in "${pids[@]}"; do wait "$p"; done
}
outs() { cat "$1"/[0-9]* | sort | uniq -c | sed 's/^ *//' | tr '\n' '|'; }
spawn() { sleep 600 & PIDS+=("$!"); LAST=$!; }
session() { printf '%s\n' "$2" >"$SESSIONS/$1"; }

# --- reserva y slots ---------------------------------------------------------------------------------
got="$(sv propose a implementer:issue:1:normal implementer:issue:2:normal reviewer:pr:9:normal)"; [ "$got" = "pending" ]; tap_check $? "propose deja el plan pendiente" "got: $got"
got="$(sv approve a)"; [ "$got" = "reserved" ]; tap_check $? "approve reserva el plan" "got: $got"
got="$(sv lease a 0)"; [ "$got" = "reserved" ]; tap_check $? "cada asignación recibe un lease reserved" "got: $got"
got="$(sv slots)"; [ "$got" = "2" ]; tap_check $? "los implementadores ocupan slot; el reviewer no" "got: $got"
got="$(sv propose b implementer:issue:3:normal implementer:issue:4:normal)"; [ "$got" = "pending" ]; tap_check $? "otro plan se propone" "got: $got"
got="$(sv approve b)"; [ "$got" = "queued" ]; tap_check $? "sin slots el plan queda en cola" "got: $got"
got="$(sv propose c implementer:issue:1:hotfix)"; [ "$got" = "pending" ]; tap_check $? "un plan sobre un issue reservado se propone" "got: $got"
got="$(sv approve c)"; [[ "$got" == *"ya está reservado"* ]]; tap_check $? "no se aprueba un issue con lease activo" "got: $got"
got="$(sv propose d implementer:issue:5:hotfix)"; [ "$got" = "pending" ]; tap_check $? "un hotfix se propone" "got: $got"
got="$(sv approve d)"; [ "$got" = "reserved" ]; tap_check $? "un hotfix que entra en el slot libre se reserva" "got: $got"
got="$(sv slots)"; [ "$got" = "3" ]; tap_check $? "tres implementadores es el máximo" "got: $got"

# --- arranque: adaptador, proceso y sesión -----------------------------------------------------------
spawn; P0=$LAST; spawn; P1=$LAST
session s0 alive; session s1 alive
got="$(ADAPTER=0 sv start a 0 "$P0" s0)"; [[ "$got" == *"no hay adaptador verificado"* ]]; tap_check $? "sin adaptador el lease no arranca" "got: $got"
got="$(sv lease a 0)"; [ "$got" = "reserved" ]; tap_check $? "sin adaptador sigue reserved" "got: $got"
got="$(sv start a 0 "$P0" s0 'Thu Jan  1 00:00:00 1970')"; [[ "$got" == *"no pudo confirmar"* ]]; tap_check $? "otra hora de inicio no es el mismo proceso" "got: $got"
got="$(sv start a 0 "$P0" nadie)"; [[ "$got" == *"no pudo confirmar"* ]]; tap_check $? "una sesión que el adaptador no ve no arranca" "got: $got"
got="$(sv start a 0 "$P0" s0)"; [ "$got" = "running" ]; tap_check $? "con proceso y sesión confirmados arranca" "got: $got"
got="$(sv events lease.started)"; [ "$got" = "1" ]; tap_check $? "el arranque deja un evento lease.started" "got: $got"
got="$(sv start a 1 "$P0" s1)"; [[ "$got" == *"lease ambiguo"* ]]; tap_check $? "el mismo proceso no toma dos leases" "got: $got"
got="$(sv start a 1 "$P1" s0)"; [[ "$got" == *"lease ambiguo"* ]]; tap_check $? "la misma sesión no toma dos leases" "got: $got"
got="$(sv start a 0 "$P0" s0)"; [[ "$got" == *"no está reservado"* ]]; tap_check $? "un lease no arranca dos veces" "got: $got"
got="$(sv start a 1 "$P1" s1)"; [ "$got" = "running" ]; tap_check $? "el segundo implementador arranca" "got: $got"
got="$(sv cancel a)"; [[ "$got" == *"leases iniciados"* ]]; tap_check $? "no se cancela un plan con leases iniciados" "got: $got"

# --- heartbeat y stale -------------------------------------------------------------------------------
got="$(sv heartbeat a 0 "$P1" s0)"; [[ "$got" == *"no coincide"* ]]; tap_check $? "un heartbeat con otra identidad se rechaza" "got: $got"
BEFORE=$(sv events lease.started)
got="$(OFFSET=120 sv heartbeat a 0 "$P0" s0)"; [ "$got" = "running" ]; tap_check $? "el heartbeat renueva el lease" "got: $got"
got="$(sv events lease.started)"; [ "$got" = "$BEFORE" ]; tap_check $? "el heartbeat no escribe eventos" "got: $got"
got="$(OFFSET=360 sv reconcile)"; [ "$got" = "stale=1 released=0 human=1" ]; tap_check $? "a los 5 min sin heartbeat el lease 1 queda stale y retenido" "got: $got"
got="$(sv lease a 0)"; [ "$got" = "running" ]; tap_check $? "el lease 0, renovado a los 2 min, sigue running" "got: $got"
got="$(sv lease a 1)"; [ "$got" = "stale" ]; tap_check $? "el lease 1 pasa a stale" "got: $got"
got="$(sv slots)"; [ "$got" = "3" ]; tap_check $? "un lease stale conserva su slot" "got: $got"
got="$(OFFSET=360 sv heartbeat a 1 "$P0" s1)"; [[ "$got" == *"no coincide"* ]]; tap_check $? "un lease stale no vuelve con otra identidad" "got: $got"
session s1 unknown
got="$(OFFSET=360 sv heartbeat a 1 "$P1" s1)"; [[ "$got" == *"sigue stale"* ]]; tap_check $? "sin sesión confirmada un lease stale no vuelve" "got: $got"
session s1 absent
got="$(OFFSET=360 sv heartbeat a 1 "$P1" s1)"; [[ "$got" == *"sigue stale"* ]]; tap_check $? "con la sesión ausente un lease stale no vuelve" "got: $got"
session s1 alive
got="$(OFFSET=360 ADAPTER=0 sv heartbeat a 1 "$P1" s1)"; [[ "$got" == *"no hay adaptador"* ]]; tap_check $? "sin adaptador un lease stale no vuelve" "got: $got"
got="$(sv lease a 1)"; [ "$got" = "stale" ]; tap_check $? "los heartbeats rechazados lo dejan stale" "got: $got"
got="$(sv events lease.recovered)"; [ "$got" = "0" ]; tap_check $? "un heartbeat rechazado no escribe lease.recovered" "got: $got"
got="$(OFFSET=360 sv heartbeat a 1 "$P1" s1)"; [ "$got" = "running" ]; tap_check $? "misma identidad con proceso y sesión vivos: vuelve a running" "got: $got"
got="$(sv field a 1 stale_at)"; [ "$got" = "None" ]; tap_check $? "al volver se limpia stale_at" "got: $got"
got="$(sv events lease.recovered)"; [ "$got" = "1" ]; tap_check $? "la recuperación deja un evento lease.recovered" "got: $got"
got="$(OFFSET=420 sv heartbeat a 1 "$P1" s1)"; [ "$got" = "running" ]; tap_check $? "un heartbeat común después no escribe otro evento" "got: $got"
got="$(sv events lease.recovered)"; [ "$got" = "1" ]; tap_check $? "sigue habiendo un solo lease.recovered" "got: $got"
got="$(OFFSET=650 sv heartbeat a 0 "$P0" s0)"; [ "$got" = "running" ]; tap_check $? "el lease 0 se renueva" "got: $got"
got="$(OFFSET=730 sv reconcile)"; [ "$got" = "stale=1 released=0 human=1" ]; tap_check $? "sin heartbeat otra vez, el lease 1 vuelve a stale" "got: $got"
got="$(OFFSET=360 sv reconcile --dry-run)"; [ "$got" = "stale=0 released=0 human=1" ]; tap_check $? "dry-run informa el retenido" "got: $got"

# --- liberación verificada ---------------------------------------------------------------------------
kill "$P1"; wait "$P1" 2>/dev/null || true
got="$(OFFSET=360 sv reconcile)"; [ "$got" = "stale=0 released=0 human=1" ]; tap_check $? "proceso muerto con sesión viva: no se libera" "got: $got"
session s1 raise
got="$(OFFSET=360 sv reconcile)"; [ "$got" = "stale=0 released=0 human=1" ]; tap_check $? "si el adaptador falla, no se libera" "got: $got"
session s1 unknown
got="$(OFFSET=360 sv reconcile)"; [ "$got" = "stale=0 released=0 human=1" ]; tap_check $? "sesión desconocida: no se libera" "got: $got"
session s1 absent
got="$(OFFSET=360 sv reconcile --dry-run)"; [ "$got" = "stale=0 released=1 human=0" ]; tap_check $? "dry-run dice que liberaría" "got: $got"
got="$(sv lease a 1)"; [ "$got" = "stale" ]; tap_check $? "dry-run no escribe" "got: $got"
got="$(OFFSET=360 ADAPTER=0 sv reconcile)"; [ "$got" = "stale=0 released=0 human=1" ]; tap_check $? "sin adaptador no se libera" "got: $got"
got="$(OFFSET=360 sv reconcile)"; [ "$got" = "stale=0 released=1 human=0" ]; tap_check $? "proceso y sesión ausentes: se libera" "got: $got"
got="$(sv lease a 1)"; [ "$got" = "released" ]; tap_check $? "el lease queda released" "got: $got"
got="$(sv events lease.released)"; [ "$got" = "1" ]; tap_check $? "la liberación deja un evento lease.released" "got: $got"

# --- cierre del lease y del plan ---------------------------------------------------------------------
got="$(sv finish a 0)"; [[ "$got" == *"no se verificó"* ]]; tap_check $? "no se cierra con el proceso vivo" "got: $got"
kill "$P0"; wait "$P0" 2>/dev/null || true
got="$(sv finish a 0)"; [[ "$got" == *"no se verificó"* ]]; tap_check $? "no se cierra con la sesión viva" "got: $got"
session s0 absent
got="$(sv plan a)"; [ "$got" = "reserved" ]; tap_check $? "el plan sigue reservado mientras falte un lease" "got: $got"
got="$(sv finish a 2)"; [[ "$got" == *"no está iniciado"* ]]; tap_check $? "el reviewer sin arrancar no se cierra" "got: $got"
got="$(sv cancel d)"; [ "$got" = "cancelled" ]; tap_check $? "un plan sin leases iniciados se cancela" "got: $got"
got="$(sv lease d 0)"; [ "$got" = "cancelled" ]; tap_check $? "cancelar cancela sus leases" "got: $got"
got="$(sv plan b)"; [ "$got" = "reserved" ]; tap_check $? "cancelar libera slots y promueve la cola" "got: $got"
spawn; P2=$LAST; session s2 alive
got="$(sv start a 2 "$P2" s2)"; [ "$got" = "running" ]; tap_check $? "arranca el reviewer" "got: $got"
kill "$P2"; wait "$P2" 2>/dev/null || true; session s2 absent
got="$(sv finish a 2)"; [ "$got" = "completed" ]; tap_check $? "el reviewer se cierra con salida verificada" "got: $got"
got="$(sv finish a 0)"; [ "$got" = "completed" ]; tap_check $? "el lease 0 se cierra con salida verificada" "got: $got"
got="$(sv plan a)"; [ "$got" = "closed" ]; tap_check $? "con todos los leases terminados el plan se cierra" "got: $got"
got="$(sv events plan.closed)"; [ "$got" = "1" ]; tap_check $? "el cierre deja un evento plan.closed" "got: $got"
got="$(sv slots)"; [ "$got" = "2" ]; tap_check $? "el plan cerrado ya no ocupa slots" "got: $got"

# --- carreras: varios procesos a la vez sobre el mismo store -----------------------------------------
export XDG_STATE_HOME="$TMP/race"
R="$TMP/r"
race "$R/p" propose r1 implementer:issue:7:normal \; propose r2 implementer:issue:7:normal \; \
            propose r3 implementer:issue:7:normal \; propose r4 implementer:issue:7:normal \; \
            propose r5 implementer:issue:7:normal \; propose r6 implementer:issue:7:normal
got="$(outs "$R/p")"; [ "$got" = "6 pending|" ]; tap_check $? "seis propose simultáneos terminan bien" "got: $got"
got="$(sv plans pending)"; [ "$got" = "6" ]; tap_check $? "ningún propose simultáneo pierde su plan" "got: $got"
race "$R/dup" propose d1 implementer:issue:8:normal \; propose d1 implementer:issue:8:normal \; \
              propose d1 implementer:issue:8:normal
got="$(outs "$R/dup")"; [ "$got" = "2 error: run_id ya existe|1 pending|" ]; tap_check $? "tres propose con el mismo run_id: uno solo entra" "got: $got"
race "$R/a" approve r1 \; approve r2 \; approve r3 \; approve r4 \; approve r5 \; approve r6
got="$(grep -l '^reserved$' "$R/a"/[0-9]* | wc -l | tr -d ' ')"; [ "$got" = "1" ]; tap_check $? "seis approve sobre el mismo issue: uno solo reserva" "got: $got"
got="$(grep -l 'ya está reservado' "$R/a"/[0-9]* | wc -l | tr -d ' ')"; [ "$got" = "5" ]; tap_check $? "los otros cinco ven el issue reservado" "got: $got"
got="$(sv plans reserved)"; [ "$got" = "1" ]; tap_check $? "el estado tiene un solo plan reservado" "got: $got"
got="$(sv events plan.reserved)"; [ "$got" = "1" ]; tap_check $? "el bus tiene un solo plan.reserved" "got: $got"
got="$(sv slots)"; [ "$got" = "1" ]; tap_check $? "el issue ocupa un solo slot" "got: $got"

export XDG_STATE_HOME="$TMP/race-slots"
for n in 1 2 3 4 5 6; do sv propose "s$n" "implementer:issue:2$n:normal" >/dev/null; done
race "$R/s" approve s1 \; approve s2 \; approve s3 \; approve s4 \; approve s5 \; approve s6
got="$(outs "$R/s")"; [ "$got" = "3 queued|3 reserved|" ]; tap_check $? "seis approve en issues distintos: tres reservan y tres esperan" "got: $got"
got="$(sv slots)"; [ "$got" = "3" ]; tap_check $? "la carrera no pasa el límite de tres implementadores" "got: $got"
got="$(sv events plan.queued)"; [ "$got" = "3" ]; tap_check $? "el bus registra los tres encolados" "got: $got"
export XDG_STATE_HOME="$TMP/state"

# --- estado viejo y CLI ------------------------------------------------------------------------------
got="$(sv legacy b)"; [ "$got" = "ok" ]; tap_check $? "se simula un estado anterior a los leases" "got: $got"
got="$(sv lease b 0)"; [ "$got" = "reserved" ]; tap_check $? "un plan reservado sin leases los recibe al leerse" "got: $got"
tap_run out 0 python3 "$ROOT/lib/supervisor.py" status
got="$out"; [[ "$got" == *'"verified_harnesses": []'* ]]; tap_check $? "status: sin adaptadores reales registrados" "got: $got"
got="$out"; [[ "$got" == *'"stale_after_seconds": 300'* ]]; tap_check $? "status muestra el umbral de stale" "got: $got"
tap_run out 0 python3 "$ROOT/lib/supervisor.py" reconcile --dry-run
got="$out"; [[ "$got" == *'"dry_run": true'* ]]; tap_check $? "el CLI expone reconcile --dry-run" "got: $got"
# approve y cancel controlan ellos mismos que no los llame un agente (no solo bin/bk): entrar directo al módulo,
# con una terminal (un pty se consigue en una línea), desde una tarea bk (BK_TASK_DIR), se niega y no cambia nada.
sv propose gate implementer:issue:91:normal >/dev/null
got=$(SV_REAL_HUMAN=1 BK_TASK_DIR="$TMP" sv approve gate)
[[ "$got" == *"error: "* ]]; tap_check $? "supervisor.approve desde una tarea se niega aunque haya terminal" "got: $got"
got="$(sv plan gate)"; [ "$got" = "pending" ]; tap_check $? "supervisor.approve negado no reserva el plan" "got: $got"
got=$(SV_REAL_HUMAN=1 BK_TASK_DIR="$TMP" sv cancel gate)
[[ "$got" == *"error: "* ]]; tap_check $? "supervisor.cancel desde una tarea se niega aunque haya terminal" "got: $got"
got="$(sv plan gate)"; [ "$got" = "pending" ]; tap_check $? "supervisor.cancel negado no cancela el plan" "got: $got"
got="$(sv cancel gate)"; [ "$got" = "cancelled" ]; tap_check $? "setup: se limpia el plan del control" "got: $got"

# bk supervisor sin subcomando: el uso del supervisor, no un "unbound variable" de bin/bk (set -u).
mkdir -p "$TMP/home"
tap_run out 2 env HOME="$TMP/home" "$ROOT/bin/bk" supervisor
[ "$TAP_RC" = 2 ]; tap_check $? "bk supervisor sin subcomando sale con el código de uso" "status $TAP_RC"
[[ "$out" == *"uso: bk supervisor"* ]]; tap_check $? "bk supervisor sin subcomando muestra el uso" "got: $out"
[[ "$out" != *"unbound variable"* ]]; tap_check $? "bk supervisor sin subcomando no corta por set -u" "got: $out"
tap_run out 0 python3 -c 'import os, sys; print(oct(os.stat(sys.argv[1]).st_mode & 0o777)[2:])' "$STORE"
[ "$out" = 700 ]; tap_check $? "el store es privado" "got: $out"

tap_done
