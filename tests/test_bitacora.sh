#!/usr/bin/env bash
# shellcheck disable=SC2319  # "<condición>; tap_check $?" es el patrón de los tests (tap.sh)
# bk bitacora [--to <terminal>] [tema]: le escribe /bitacora [tema] a un chat de Claude (la skill bitacora del kit,
# barrilete-kit#343): el de --to o el de la terminal desde donde corre. Con un Orca falso y HOME en un directorio
# temporal: no le escribe a ninguna terminal real ni lee el estado de los agentes de verdad.
set -u
HERE="$(cd "$(dirname "$0")" && pwd)"; ROOT="$(dirname "$HERE")"
# shellcheck disable=SC1091  # tap.sh se carga en tiempo de ejecución
. "$ROOT/scripts/agents/tap.sh"
tap_begin "tests/test_bitacora.sh"
TMP=$(cd "$(mktemp -d)" && pwd -P)
# shellcheck disable=SC2016  # se expande al salir, no ahora
tap_at_exit 'rm -rf "$TMP"'
export HOME="$TMP/home" XDG_STATE_HOME="$TMP/state" PYTHONPYCACHEPREFIX="$TMP/pycache"; mkdir -p "$HOME"
# shellcheck source=/dev/null
. "$HERE/orca_fake.sh"; orca_fake "$TMP/fake"
export PATH="$TMP/fake:$PATH"
STATE="$HOME/.cache/sketchybar/agents"; mkdir -p "$STATE"
out=""
# term_1 es un chat de Claude (el hook dejó su estado); term_2, una shell
echo '{"n": 2, "terminals": [{"handle": "term_1", "title": "chat", "worktreePath": "/p", "command": ""}, {"handle": "term_2", "title": "", "worktreePath": "/p", "command": ""}]}' >"$OR_FAKE/state.json"
echo '{"pane": "term_1", "state": "done", "ts": 5}' >"$STATE/sesion-1.json"
bita() { : >"$OR_FAKE/log"; tap_run out "$1" "$ROOT/bin/bk" bitacora "${@:2}"; }

bita 0 --to term_1 decidir la ruta
[ "$(orca_sent)" = "term_1 /bitacora decidir la ruta" ]; tap_check $? "--to un chat de Claude: le pide /bitacora <tema>" "$(orca_sent)"
bita 0 --to term_1 "   "
[ "$(orca_sent)" = "term_1 /bitacora" ]; tap_check $? "un tema en blanco no deja un espacio colgando" "«$(orca_sent)»"
bita 1 --to term_2 algo
[ -z "$(orca_sent)" ]; tap_check $? "una terminal sin Claude: no le escribe a nadie" "$(orca_sent)"
[[ "$out" == *"no es un chat de Claude"* ]]; tap_check $? "una terminal sin Claude: dice por qué" "$out"
export ORCA_TERMINAL_HANDLE=term_1
bita 0 tema
unset ORCA_TERMINAL_HANDLE
[ "$(orca_sent)" = "term_1 /bitacora tema" ]; tap_check $? "sin --to: la terminal desde donde corre" "$(orca_sent)"

# Un menú abierto (pregunta con opciones): el Enter elegiría la opción marcada, así que no escribe
printf '  Elegí una\n  ❯ 1. Sí\n    2. No\n  Enter to select · Esc to cancel\n' >"$OR_FAKE/screen-term_1"
bita 1 --to term_1 tema
[ -z "$(orca_sent)" ]; tap_check $? "con un menú abierto en el chat no le escribe" "$(orca_sent)"
rm -f "$OR_FAKE/screen-term_1"
: >"$OR_FAKE/read-falla"
bita 1 --to term_1 tema
[ -z "$(orca_sent)" ]; tap_check $? "si no puede leer la pantalla del chat no le escribe" "$(orca_sent)"
rm -f "$OR_FAKE/read-falla"

n=$(find "$ROOT/lib" -maxdepth 1 -name 'bitacora.*' | wc -l | tr -d ' ')
[ "$n" = "0" ]; tap_check $? "la bitácora generada ya no está en lib/" "got '$n'"
# La paleta (lib/palette.py) acepta el tema vacío
tap_run out 0 python3 -c "import sys; sys.path.insert(0, sys.argv[1]); import palette as P; print([e for e in P.ENTRIES if e[2] == 'bitacora'])" "$ROOT/lib"
[[ "$out" == *"vacío"* ]]; tap_check $? "paleta: el tema es opcional" "$out"

tap_done
