#!/usr/bin/env bash
# lib/harness_marks.py: el lector común de marcas de sesión, usado por Codex (#40) además de Claude Code (#39).
# Todo va a un XDG_STATE_HOME temporal; sin procesos reales (el proceso de la marca es falso) y sin escribir
# fuera del tmp. No registra ningún adaptador en HARNESS_ADAPTERS.
set -u
HERE="$(cd "$(dirname "$0")" && pwd)"; ROOT="$(dirname "$HERE")"
# shellcheck disable=SC1091  # tap.sh se carga en tiempo de ejecución
. "$ROOT/scripts/agents/tap.sh"
tap_begin "tests/test_harness_marks.sh"
TMP=$(mktemp -d); TMP=$(cd "$TMP" && pwd -P)
# shellcheck disable=SC2016  # se expande al salir, no ahora
tap_at_exit 'rm -rf "$TMP"'
export XDG_STATE_HOME="$TMP/state" PYTHONPYCACHEPREFIX="$TMP/pycache" HM_LIB="$ROOT/lib"
MARKS="$XDG_STATE_HOME/bk/supervisor/sessions"; mkdir -p "$MARKS"
out=""                                  # lo asigna tap_run

cat >"$TMP/hm.py" <<'PY'
import json, os, sys
sys.path.insert(0, os.environ["HM_LIB"])
import harness_marks as hm, supervisor_codex as sc

cmd, args = sys.argv[1], sys.argv[2:]
if cmd == "put":      # put <archivo sin .json> <cambios JSON> [claves a quitar…]
    name, over = args[0], json.loads(args[1])
    sid = name.split("-", 1)[1] if name.startswith("codex-") else name
    mark = {"schema": 1, "harness": "codex", "session_id": sid, "pid": 4242,
            "process_start": "Sat Nov 28 05:00:00 2026", "started_at": "2026-11-28T05:00:00Z",
            "ended_at": None, "run_id": None, "lease_id": None}
    mark.update(over)
    for key in args[2:]:
        del mark[key]
    with open(os.path.join(os.environ["XDG_STATE_HOME"], "bk/supervisor/sessions", name + ".json"), "w") as f:
        json.dump(mark, f)
elif cmd == "raw":    # raw <ruta relativa a sessions/> <session_id de adentro> <harness de adentro> [relleno]: marca válida en esa ruta
    rel, sid, harness = args[:3]
    mark = {"schema": 1, "harness": harness, "session_id": sid, "pid": 4242,
            "process_start": "Sat Nov 28 05:00:00 2026", "started_at": "2026-11-28T05:00:00Z",
            "ended_at": None, "run_id": None, "lease_id": None}
    with open(os.path.join(os.environ["XDG_STATE_HOME"], "bk/supervisor/sessions", rel), "w") as f:
        f.write(json.dumps(mark) + (" " * int(args[3]) if len(args) > 3 else ""))
elif cmd == "read":   # read <harness> <session_id>
    mark = hm.read_mark(args[0], args[1])
    print("none" if mark is None else mark["session_id"] + " " + ",".join(sorted(mark)))
elif cmd == "state":  # state <session_id> <proceso JSON|null>: el adaptador de Codex con el lector común
    proc = json.loads(args[1])
    adapter = sc.CodexAdapter(read_mark=hm.read_mark, process_info=lambda pid: None if proc is None else tuple(proc),
                              evidence={k: True for k in sc.EVIDENCE})
    print(adapter.session_state(args[0]))
elif cmd == "default":  # default <session_id> <proceso JSON> <evidencia: all|none>: el adaptador sin inyectar el lector
    proc = json.loads(args[1])
    evidence = {k: True for k in sc.EVIDENCE} if args[2] == "all" else None
    print(sc.CodexAdapter(process_info=lambda pid: tuple(proc), evidence=evidence).session_state(args[0]))
PY
hm() { tap_run out 0 python3 "$TMP/hm.py" "$@"; }
# es <esperado> <descripción> <args de hm.py…>: corre hm.py y compara su salida.
es() {
  local want="$1" d="$2" r=1; shift 2
  hm "$@"
  if [ "$out" = "$want" ]; then r=0; fi
  tap_check "$r" "$d" "$out"
}
P='["Sat Nov 28 05:00:00 2026","/opt/homebrew/bin/codex"]'
KEYS="ended_at,harness,lease_id,pid,process_start,run_id,schema,session_id,started_at"

# 1. Una marca válida de Codex.
hm put codex-s-ok '{}'
es "s-ok $KEYS" "una marca de Codex válida se lee con las claves del schema 1" read codex s-ok
es alive "el adaptador de Codex con el lector común: marca viva y proceso codex es alive" state s-ok "$P"
hm put codex-s-end '{"ended_at":"2026-11-28T06:00:00Z"}'
es absent "el adaptador de Codex con el lector común: ended_at y proceso ausente es absent" state s-end null

# 2. Claves propias de Codex: se aceptan, pero un subagente o app-server no se acredita.
hm put codex-s-parent '{"parent_thread_id":"t-0"}'
es "s-parent ended_at,harness,lease_id,parent_thread_id,pid,process_start,run_id,schema,session_id,started_at" "parent_thread_id en la marca de Codex se lee" read codex s-parent
es unknown "marca de un subagente (parent_thread_id): unknown" state s-parent "$P"
hm put codex-s-app '{"transport":"app-server"}'
es "s-app ended_at,harness,lease_id,pid,process_start,run_id,schema,session_id,started_at,transport" "transport en la marca de Codex se lee" read codex s-app
es unknown "marca de una sesión de app-server: unknown, aunque el proceso sea codex" state s-app "$P"
hm put codex-s-extra '{"extra":1}'
es none "una clave fuera del schema: no se lee" read codex s-extra
hm put codex-s-parent-int '{"parent_thread_id":7}'
es none "parent_thread_id que no es texto ni null: no se lee" read codex s-parent-int
hm put codex-s-transport-int '{"transport":7}'
es none "transport que no es texto ni null: no se lee" read codex s-transport-int

# 3. La ruta: harness conocido, session_id válido, nada fuera de sessions/ ni de otro harness.
es none "sin marca: no se lee" read codex s-missing
# Cada caso deja una marca válida en la ruta que el control debe impedir, para que no falle por otro motivo.
mkdir -p "$MARKS/otro" "$MARKS/codex-x"
hm raw otro-s-ok.json s-ok otro
es none "harness desconocido: no se lee aunque exista otro-<id>.json" read otro s-ok
hm raw x-s-ok.json s-ok "codex/../x"
es none "harness con una ruta adentro: no se lee aunque exista el archivo al que apunta" read "codex/../x" s-ok
hm raw codex-.json "" codex
es none "harness vacío: no se lee" read "" s-ok
hm raw s-trav.json "x/../s-trav" codex
es none "session_id con una ruta: no se lee fuera del prefijo aunque exista el archivo" read codex "x/../s-trav"
es none "session_id vacío: no se lee" read codex ""
hm put claude-code-s-cc '{"harness":"claude-code","session_id":"s-cc"}'
es none "la marca de Claude Code no se lee como la de Codex" read codex s-cc
hm put codex-s-cross '{"harness":"claude-code"}'
es none "una marca de Codex que dice ser de otro harness: no se lee" read codex s-cross
hm put codex-s-name '{"session_id":"s-otra"}'
es none "el session_id de adentro no coincide con el nombre: no se lee" read codex s-name
hm raw ../afuera.json s-link codex
ln -s "$MARKS/../afuera.json" "$MARKS/codex-s-link.json"
es none "una marca que es un enlace simbólico: no se lee aunque apunte a una marca válida" read codex s-link
mkfifo "$MARKS/codex-s-fifo.json"
es none "un FIFO en lugar de la marca: no se lee y no se cuelga" read codex s-fifo
hm raw codex-s-big.json s-big codex 5000
es none "una marca más grande que el límite: no se lee aunque sea JSON válido" read codex s-big
printf '{no es json' >"$MARKS/codex-s-bad.json"
es none "una marca ilegible: no se lee" read codex s-bad

# 4. Contenido que no se puede acreditar: unknown, y en Codex el PID puede faltar (ADR-003).
hm put codex-s-nopid '{"pid":null}'
es none "marca de Codex sin PID (el PID de Codex es unknown): no se lee" read codex s-nopid
es unknown "marca de Codex sin PID: unknown" state s-nopid "$P"
hm put codex-s-bool '{"pid":true}'
es none "pid booleano: no se lee" read codex s-bool
hm put codex-s-schema '{"schema":2}'
es none "otro schema: no se lee" read codex s-schema
hm put codex-s-notz '{"started_at":"2026-11-28T05:00:00"}'
es none "started_at sin zona horaria: no se lee" read codex s-notz
hm put codex-s-back '{"ended_at":"2026-11-28T04:00:00Z"}'
es none "ended_at anterior a started_at: no se lee" read codex s-back

# 5. Por defecto el adaptador de Codex usa el lector común; sin evidencia verificada sigue en unknown.
es alive "CodexAdapter sin read_mark usa el lector común: marca viva y proceso codex es alive" default s-ok "$P" all
es unknown "CodexAdapter sin read_mark y sin evidencia verificada: unknown aunque la marca sea válida" default s-ok "$P" none

# 6. Importar el lector no registra ningún adaptador.
tap_run out 0 python3 -c 'import os,sys; sys.path.insert(0, os.environ["HM_LIB"]); import harness_marks, supervisor_codex, supervisor; print(sorted(supervisor.HARNESS_ADAPTERS))'
r=1; if [ "$out" = "[]" ]; then r=0; fi
tap_check "$r" "importar el lector y el adaptador no registra nada en HARNESS_ADAPTERS" "$out"

tap_done
