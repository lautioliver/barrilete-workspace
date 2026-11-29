#!/usr/bin/env bash
# lib/supervisor_agy.py: candidato del adaptador de Agy (#38, ADR-003 "Acreditación por harness" y "Enlace del lease").
# Sin agentes ni procesos reales: las marcas, los procesos y la señal de sesión principal son falsos (inyectados).
# La lectura genérica de marcas es de #39; acá solo se prueba lo propio de Agy.
set -u
HERE="$(cd "$(dirname "$0")" && pwd)"; ROOT="$(dirname "$HERE")"
# shellcheck disable=SC1091  # tap.sh se carga en tiempo de ejecución
. "$ROOT/scripts/agents/tap.sh"
tap_begin "tests/test_supervisor_agy.sh"
TMP=$(mktemp -d); TMP=$(cd "$TMP" && pwd -P)
# shellcheck disable=SC2016  # se expande al salir, no ahora
tap_at_exit 'rm -rf "$TMP"'
export PYTHONPYCACHEPREFIX="$TMP/pycache"
out=""                                  # lo asigna tap_run

# drv.py <op> <marcas JSON> <procesos JSON|raise> <principales JSON|default|raise> [arg]
#   op: link (arg: "run_id lease_id"), state (arg: session_id) o model (arg: valor JSON de modelName).
#   marcas: {session_id: marca}; procesos: {pid: [hora, comando]}; principales: session_ids con señal
#   verificada de sesión principal, o default (sin señal: el adaptador tal como está hoy).
cat >"$TMP/drv.py" <<'PY'
import json, os, sys
sys.path.insert(0, os.environ["SC_LIB"])
import supervisor_agy as sa
op, marks, procs, mains = sys.argv[1], json.loads(sys.argv[2]), sys.argv[3], sys.argv[4]
arg = sys.argv[5] if len(sys.argv) > 5 else ""
def process_info(pid):
    if procs == "raise":
        raise OSError("ps falló")
    p = json.loads(procs).get(str(pid))
    return None if p is None else tuple(p)
kw = {"read_mark": lambda s: marks.get(s), "list_sessions": lambda: sorted(marks), "process_info": process_info}
if mains == "raise":
    def is_main(mark): raise RuntimeError("señal rota")
    kw["is_main"] = is_main
elif mains != "default":
    kw["is_main"] = lambda mark: mark["session_id"] in json.loads(mains)
a = sa.AgyAdapter(**kw)
if op == "link":
    print(json.dumps(a.link_mark(*arg.split())))
elif op == "state":
    print(a.session_state(arg))
else:
    print(json.dumps(a.attribution(json.loads(arg))))
PY
export SC_LIB="$ROOT/lib"
# es <esperado> <descripción> <args de drv.py…>: corre drv.py y compara su salida.
es() {
  local want="$1" d="$2" r=1; shift 2
  tap_run out 0 python3 "$TMP/drv.py" "$@"
  if [ "$out" = "$want" ]; then r=0; fi
  tap_check "$r" "$d" "$out"
}
# marca <session_id> <pid> <hora> <started_at> [JSON con campos que pisar]: una marca de Agy.
marca() {
  python3 -c 'import json,sys
m={"schema":1,"harness":"agy","session_id":sys.argv[1],"pid":int(sys.argv[2]),"process_start":sys.argv[3],
   "started_at":sys.argv[4],"ended_at":None,"run_id":"11111111-1111-4111-8111-111111111111",
   "lease_id":"22222222-2222-4222-8222-222222222222"}
m.update(json.loads(sys.argv[5]) if len(sys.argv)>5 else {}); print(json.dumps(m))' "$@"
}
# marcas <marca>…: el objeto {session_id: marca} que espera drv.py.
marcas() { python3 -c 'import json,sys; print(json.dumps({json.loads(m)["session_id"]: json.loads(m) for m in sys.argv[1:]}))' "$@"; }

RUN=11111111-1111-4111-8111-111111111111; LEASE=22222222-2222-4222-8222-222222222222
H="Sat Nov 28 05:00:00 2026"
PRINCIPAL=$(marca c-main 4242 "$H" 2026-11-28T05:00:01Z)
HIJO=$(marca c-hijo 4242 "$H" 2026-11-28T05:00:09Z)
HIJO_VIEJO=$(marca c-hijo 4242 "$H" 2026-11-28T04:59:59Z)
VIVO='{"4242":["Sat Nov 28 05:00:00 2026","/Users/x/.local/bin/agy -p hola"]}'
REUSADO='{"4242":["Sat Nov 28 07:00:00 2026","/Users/x/.local/bin/agy"]}'
OTRO_PROG='{"4242":["Sat Nov 28 05:00:00 2026","/usr/bin/python3 x.py"]}'
NADA='{}'
SOLO_P=$(marcas "$PRINCIPAL"); AMBAS=$(marcas "$PRINCIPAL" "$HIJO"); SOLO_H=$(marcas "$HIJO")
VINCULO='[4242, "Sat Nov 28 05:00:00 2026", "c-main"]'

# 1. Sin señal verificada de sesión principal (hoy): no enlaza y la sesión es unknown (el lease sigue reserved).
es null "sin señal de sesión principal, la marca principal no se enlaza" link "$SOLO_P" "$VIVO" default "$RUN $LEASE"
es unknown "sin señal de sesión principal, la sesión es unknown aunque el proceso viva" state "$SOLO_P" "$VIVO" default c-main
es unknown "sin señal de sesión principal, la sesión es unknown aunque el proceso no esté" state "$SOLO_P" "$NADA" default c-main

# 2. Con la señal (inyectada): enlaza solo la marca principal; la de un hijo sola no se enlaza.
es "$VINCULO" "con señal, enlaza la marca principal" link "$SOLO_P" "$VIVO" '["c-main"]' "$RUN $LEASE"
es null "la marca de un hijo sola no se enlaza" link "$SOLO_H" "$VIVO" '["c-main"]' "$RUN $LEASE"
es null "la marca de un hijo con el mismo lease, PID y hora tampoco se enlaza si es más vieja" link "$(marcas "$HIJO_VIEJO")" "$VIVO" '["c-main"]' "$RUN $LEASE"
es "$VINCULO" "con principal e hijo, enlaza la principal aunque el hijo sea más viejo" link "$(marcas "$PRINCIPAL" "$HIJO_VIEJO")" "$VIVO" '["c-main"]' "$RUN $LEASE"
es null "dos marcas principales de procesos distintos: ambiguo, no enlaza" link "$(marcas "$PRINCIPAL" "$(marca c-otra 5151 "$H" 2026-11-28T05:00:02Z)")" '{"4242":["Sat Nov 28 05:00:00 2026","agy"],"5151":["Sat Nov 28 05:00:00 2026","agy"]}' '["c-main","c-otra"]' "$RUN $LEASE"
es null "dos marcas principales empatadas en started_at: no enlaza" link "$(marcas "$PRINCIPAL" "$(marca c-otra 4242 "$H" 2026-11-28T05:00:01Z)")" "$VIVO" '["c-main","c-otra"]' "$RUN $LEASE"
es "$VINCULO" "dos marcas principales del mismo proceso: la más vieja, aunque se liste después" link "$(marcas "$PRINCIPAL" "$(marca c-antes 4242 "$H" 2026-11-28T05:00:05Z)")" "$VIVO" '["c-main","c-antes"]' "$RUN $LEASE"
es null "la señal falla: no enlaza" link "$SOLO_P" "$VIVO" raise "$RUN $LEASE"
es null "otro run_id: no enlaza" link "$SOLO_P" "$VIVO" '["c-main"]' "33333333-3333-4333-8333-333333333333 $LEASE"
es null "otro lease_id: no enlaza" link "$SOLO_P" "$VIVO" '["c-main"]' "$RUN 33333333-3333-4333-8333-333333333333"
es null "run_id inválido: no enlaza" link "$SOLO_P" "$VIVO" '["c-main"]' "no-es-uuid $LEASE"
es null "marca sin lease (sesión que no lanzó bk): no enlaza" link "$(marcas "$(marca c-main 4242 "$H" 2026-11-28T05:00:01Z '{"run_id":null,"lease_id":null}')")" "$VIVO" '["c-main"]' "$RUN $LEASE"
es null "proceso ausente: no enlaza" link "$SOLO_P" "$NADA" '["c-main"]' "$RUN $LEASE"
es null "PID reusado (otra hora): no enlaza" link "$SOLO_P" "$REUSADO" '["c-main"]' "$RUN $LEASE"
es null "mismo PID y hora pero otro programa: no enlaza" link "$SOLO_P" "$OTRO_PROG" '["c-main"]' "$RUN $LEASE"
es null "ps falla: no enlaza" link "$SOLO_P" raise '["c-main"]' "$RUN $LEASE"
es null "marca con ended_at (Agy no tiene evento de fin): no enlaza" link "$(marcas "$(marca c-main 4242 "$H" 2026-11-28T05:00:01Z '{"ended_at":"2026-11-28T06:00:00Z"}')")" "$VIVO" '["c-main"]' "$RUN $LEASE"

# 3. Estado de una sesión principal: sin evento de fin, solo la ausencia del proceso prueba el fin.
es alive "principal con su proceso agy vivo: alive" state "$SOLO_P" "$VIVO" '["c-main"]' c-main
es absent "principal con el proceso ausente: absent" state "$SOLO_P" "$NADA" '["c-main"]' c-main
es absent "principal con el PID reusado (otra hora): absent" state "$SOLO_P" "$REUSADO" '["c-main"]' c-main
es unknown "ps falla: unknown" state "$SOLO_P" raise '["c-main"]' c-main
es unknown "mismo PID y hora pero otro programa: unknown" state "$SOLO_P" "$OTRO_PROG" '["c-main"]' c-main
es unknown "sesión de un hijo: unknown aunque el proceso viva" state "$AMBAS" "$VIVO" '["c-main"]' c-hijo
es unknown "sesión de un hijo: unknown aunque el proceso no esté" state "$AMBAS" "$NADA" '["c-main"]' c-hijo
es unknown "la señal falla: unknown" state "$SOLO_P" "$VIVO" raise c-main
es unknown "marca con ended_at: unknown" state "$(marcas "$(marca c-main 4242 "$H" 2026-11-28T05:00:01Z '{"ended_at":"2026-11-28T06:00:00Z"}')")" "$NADA" '["c-main"]' c-main
es unknown "sin marca: unknown" state "$NADA" "$NADA" '["c-main"]' c-main

# 4. Marcas que no se pueden acreditar (aunque el lector de #39 ya las filtre, el adaptador no confía).
mala() { es unknown "$1: unknown" state "$(marcas "$(marca c-main 4242 "$H" 2026-11-28T05:00:01Z "$2")")" "$NADA" '["c-main"]' c-main; }
mala "schema desconocido" '{"schema":2}'
mala "schema true" '{"schema":true}'
mala "marca de otro harness" '{"harness":"claude-code"}'
mala "PID 1 (launchd)" '{"pid":1}'
mala "PID que no es entero" '{"pid":"4242"}'
mala "PID decimal" '{"pid":4242.0}'
mala "PID true" '{"pid":true}'
mala "sin hora de inicio" '{"process_start":""}'
mala "started_at sin zona" '{"started_at":"2026-11-28T05:00:01"}'
mala "campo de más" '{"parent":"c-x"}'
mala "lease_id que no es un uuid" '{"lease_id":"lease-1"}'
es unknown "marca de otra sesión bajo este id: unknown" state '{"c-main":'"$(marca c-otra 4242 "$H" 2026-11-28T05:00:01Z)"'}' "$VIVO" '["c-main","c-otra"]' c-main
es unknown "marca que no es un objeto: unknown" state '{"c-main":"texto"}' "$NADA" '["c-main"]' c-main
es unknown "session_id inválido (con su marca y la señal): unknown" state "$(marcas "$(marca ../c-main 4242 "$H" 2026-11-28T05:00:01Z)")" "$VIVO" '["../c-main"]' '../c-main'

# 5. Modelo exacto: el modelName que trae el hook, tal cual, o unknown; nunca el del plan ni uno deducido.
es '{"harness": "agy", "model": "gemini-4-carbon-medium"}' "modelName del hook: el modelo exacto" model '{}' "$NADA" default '"gemini-4-carbon-medium"'
es '{"harness": "agy", "model": "unknown"}' "sin modelName: unknown" model '{}' "$NADA" default 'null'
es '{"harness": "agy", "model": "unknown"}' "modelName vacío: unknown" model '{}' "$NADA" default '""'
es '{"harness": "agy", "model": "unknown"}' "modelName que no es texto: unknown" model '{}' "$NADA" default '42'
es '{"harness": "agy", "model": "unknown"}' "modelName con espacios: unknown" model '{}' "$NADA" default '"gemini 4"'
es '{"harness": "agy", "model": "unknown"}' "modelName demasiado largo: unknown" model '{}' "$NADA" default "\"$(printf 'm%.0s' $(seq 129))\""
es '{"harness": "agy", "model": "unknown"}' "modelName con salto de línea: unknown" model '{}' "$NADA" default '"gemini\n"'

# 7. El process_info real, con ps falso: una falla de medición nunca es absent (#38, revisión de Codex).
# pinfo.py <horas JSON> <ps de comando JSON>: horas es la secuencia que devuelve process_start_time en cada
# llamada ("raise" = OSError); ps de comando es [rc, stdout]. Imprime session_state de una marca principal
# y el PATH con que se llamó a ps.
cat >"$TMP/pinfo.py" <<'PY2'
import json, os, sys
sys.path.insert(0, os.environ["SC_LIB"])
import subprocess, supervisor_agy as sa
starts, cmd = json.loads(sys.argv[1]), json.loads(sys.argv[2])
def start_time(pid):
    v = starts.pop(0)
    if v == "raise":
        raise OSError("ps falló")
    return v
paths = []
def run(argv, **kw):
    paths.append((kw.get("env") or {}).get("PATH", "heredado"))
    return subprocess.CompletedProcess(argv, cmd[0], cmd[1], "")
sa.supervisor.process_start_time = start_time
sa.subprocess.run = run
m = {"schema": 1, "harness": "agy", "session_id": "c-main", "pid": 4242, "process_start": "H",
     "started_at": "2026-11-28T05:00:01Z", "ended_at": None, "run_id": None, "lease_id": None}
a = sa.AgyAdapter(read_mark=lambda s: m if s == "c-main" else None, list_sessions=lambda: ["c-main"],
                  is_main=lambda mark: True)
print(a.session_state("c-main"), ",".join(paths))
PY2
r=1                                     # lo asigna igual
# pi <horas> <ps de comando>: corre pinfo.py; igual <esperado>: r=0 si la salida es esa.
pi() { tap_run out 0 python3 "$TMP/pinfo.py" "$@"; }
igual() { r=1; if [ "$out" = "$1" ]; then r=0; fi; }
pi '["H", "H"]' '[0, "/x/agy\n"]'; igual "alive /bin:/usr/bin"; tap_check "$r" "ps real: PID vivo y comando agy, con el PATH fijo de supervisor" "$out"
pi '["H", "otra"]' '[0, "/x/agy\n"]'; igual "absent /bin:/usr/bin"; tap_check "$r" "el PID se reusó mientras se leía el comando: absent, no el comando de otro" "$out"
pi '["H", "H"]' '[1, ""]'; igual "unknown /bin:/usr/bin"; tap_check "$r" "PID vivo y falla la lectura del comando: unknown, no absent" "$out"
pi '["H", "H"]' '[0, ""]'; igual "unknown /bin:/usr/bin"; tap_check "$r" "PID vivo y el comando sale vacío: unknown, no absent" "$out"
pi '["H", "raise"]' '[1, ""]'; igual "unknown /bin:/usr/bin"; tap_check "$r" "falla la lectura del comando y la nueva consulta del PID también: unknown" "$out"
pi '["H", null]' '[1, ""]'; igual "absent /bin:/usr/bin"; tap_check "$r" "falla la lectura del comando y el PID ya no está: absent verificado" "$out"
pi '["H", "otra"]' '[1, ""]'; igual "absent /bin:/usr/bin"; tap_check "$r" "falla la lectura del comando y el PID es de otro proceso: absent verificado" "$out"
pi '[null]' '[0, "agy"]'; igual "absent "; tap_check "$r" "el PID no está: absent sin leer el comando" "$out"

# 8. Señal de sesión principal: el conversation_id que informa el proceso que lanzó bk, cruzado con su marca
# (evidencia de agy 1.5.19 en tests/fixtures/agy/: salida JSON e init de stream-json, en modo headless).
# lp.py <fixture> <fuente: output_json|stream> <ajustes JSON> <link|sesión>: arma is_main con launched_main y
# conversation_of, y enlaza o da session_state. Ajustes: drop (sesión cuya marca falta), pid (otro PID del
# lanzamiento), conversation_id (otro valor en la salida JSON), stream (otras líneas de stdout).
cat >"$TMP/lp.py" <<'PY2'
import json, os, sys
sys.path.insert(0, os.environ["SC_LIB"])
import supervisor_agy as sa
fx = json.load(open(sys.argv[1])); src, adj, op = sys.argv[2], json.loads(sys.argv[3]), sys.argv[4]
launch = fx["launch"]
if src == "stream":  # las líneas del stdout que abrió el lanzador, una por evento
    lines = adj.get("stream", [json.dumps(e) for e in launch["stream"]])
    conversation = sa.init_conversation(iter(lines))
else:
    output = dict(launch[src])
    if "conversation_id" in adj:
        output["conversation_id"] = adj["conversation_id"]
    conversation = sa.conversation_of(output)
marks = {m["session_id"]: m for m in fx["marks"] if m["session_id"] != adj.get("drop")}
procs = {launch["pid"]: (launch["process_start"], launch["command"])}
a = sa.AgyAdapter(read_mark=marks.get, list_sessions=lambda: sorted(marks), process_info=procs.get,
                  is_main=sa.launched_main(adj.get("pid", launch["pid"]), conversation))
print(json.dumps(a.link_mark(fx["run_id"], fx["lease_id"])) if op == "link" else a.session_state(op))
PY2
FX="$ROOT/tests/fixtures/agy"
MAIN=0a1b2c3d-0000-4000-8000-00000000000a; HIJA=0a1b2c3d-0000-4000-8000-00000000000c
V8="[4242, \"Sat Nov 28 05:00:00 2026\", \"$MAIN\"]"
lp() { tap_run out 0 python3 "$TMP/lp.py" "$@"; }
lp "$FX/solo.json" output_json '{}' link; igual "$V8"; tap_check "$r" "solo: la salida JSON del proceso enlaza su marca" "$out"
lp "$FX/con-hijo.json" output_json '{}' link; igual "$V8"; tap_check "$r" "con hijo: enlaza la marca del padre, no la del hijo" "$out"
lp "$FX/con-hijo.json" stream '{}' link; igual "$V8"; tap_check "$r" "con hijo: el init del stdout del lanzamiento enlaza la marca del padre" "$out"
lp "$FX/con-hijo.json" stream '{"stream":[]}' link; igual "null"; tap_check "$r" "stream-json sin eventos: no se enlaza (el lease sigue reserved)" "$out"
lp "$FX/con-hijo.json" output_json "{\"drop\":\"$MAIN\"}" link; igual "null"; tap_check "$r" "con hijo y sin la marca del padre: la del hijo sola no se enlaza" "$out"
lp "$FX/con-hijo.json" output_json '{"pid":5151}' link; igual "null"; tap_check "$r" "la conversación del lanzamiento con otro PID: no se enlaza" "$out"
lp "$FX/con-hijo.json" output_json '{"conversation_id":null}' link; igual "null"; tap_check "$r" "salida sin conversation_id: no se enlaza" "$out"
lp "$FX/con-hijo.json" output_json '{"conversation_id":"../x"}' link; igual "null"; tap_check "$r" "conversation_id inválido en la salida: no se enlaza" "$out"
lp "$FX/con-hijo.json" output_json '{}' "$MAIN"; igual "alive"; tap_check "$r" "con hijo: la sesión del padre está viva" "$out"
lp "$FX/con-hijo.json" output_json '{}' "$HIJA"; igual "unknown"; tap_check "$r" "con hijo: la sesión del hijo es unknown aunque comparta el proceso" "$out"

# 9. init_conversation: en stream-json solo vale el evento init, y tiene que ser el primero del stdout del lanzamiento.
# ic.py <líneas JSON>: imprime lo que devuelve init_conversation y cuántas líneas leyó (no consume más que la del init).
cat >"$TMP/ic.py" <<'PY2'
import json, os, sys
sys.path.insert(0, os.environ["SC_LIB"])
import supervisor_agy as sa
lines = iter(json.loads(sys.argv[1])); read = []
def stream():
    for l in lines:
        read.append(l); yield l
print(json.dumps(sa.init_conversation(stream())), len(read))
PY2
ID=0a1b2c3d-0000-4000-8000-00000000000a
ic() { tap_run out 0 python3 "$TMP/ic.py" "$1"; }
ic "[\"{\\\"event\\\":\\\"init\\\",\\\"conversation_id\\\":\\\"$ID\\\"}\\n\", \"{}\"]"; igual "\"$ID\" 1"; tap_check "$r" "init primero: su conversation_id, sin leer más" "$out"
ic '["{\"event\":\"result\",\"result\":{\"conversation_id\":\"c-1\"}}"]'; igual "null 1"; tap_check "$r" "el primer evento no es init: None" "$out"
ic '["{\"event\":\"message\"}", "{\"event\":\"init\",\"conversation_id\":\"c-1\"}"]'; igual "null 1"; tap_check "$r" "un init después de otro evento no vale: None" "$out"
ic '["{\"event\":\"init\"}"]'; igual "null 1"; tap_check "$r" "init sin conversation_id: None" "$out"
ic '["{\"event\":\"init\",\"conversation_id\":\"../x\"}"]'; igual "null 1"; tap_check "$r" "init con un id inválido: None" "$out"
ic '["{\"event\":\"init\",\"conversation_id\":7}"]'; igual "null 1"; tap_check "$r" "init con un id que no es texto: None" "$out"
ic '["{\"event\":\"INIT\",\"conversation_id\":\"c-1\"}"]'; igual "null 1"; tap_check "$r" "otro nombre de evento: None" "$out"
ic '["no es json", "{\"event\":\"init\",\"conversation_id\":\"c-1\"}"]'; igual "null 1"; tap_check "$r" "la primera línea no es JSON: None" "$out"
ic '["[\"event\", \"init\"]"]'; igual "null 1"; tap_check "$r" "la primera línea no es un objeto: None" "$out"
ic '[]'; igual "null 0"; tap_check "$r" "stdout vacío: None" "$out"
ic "[\"{\\\"event\\\":\\\"init\\\",\\\"conversation_id\\\":\\\"c-1\\\",\\\"x\\\":\\\"$(printf 'a%.0s' $(seq 5000))\\\"}\"]"; igual "null 1"; tap_check "$r" "una línea de init demasiado larga: None" "$out"

# 6. El adaptador no se registra (#38: bk run sigue sin reservar hasta el último issue de la épica).
tap_run out 0 python3 -c 'import os,sys; sys.path.insert(0, os.environ["SC_LIB"]); import supervisor_agy, supervisor; print(sorted(supervisor.HARNESS_ADAPTERS))'
r=1; if [ "$out" = "[]" ]; then r=0; fi
tap_check "$r" "importar el adaptador no lo registra en HARNESS_ADAPTERS" "$out"

tap_done
