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

# 6. El adaptador no se registra (#38: bk run sigue sin reservar hasta el último issue de la épica).
tap_run out 0 python3 -c 'import os,sys; sys.path.insert(0, os.environ["SC_LIB"]); import supervisor_agy, supervisor; print(sorted(supervisor.HARNESS_ADAPTERS))'
r=1; if [ "$out" = "[]" ]; then r=0; fi
tap_check "$r" "importar el adaptador no lo registra en HARNESS_ADAPTERS" "$out"

tap_done
