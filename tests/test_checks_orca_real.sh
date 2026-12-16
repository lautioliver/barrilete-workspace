#!/usr/bin/env bash
# shellcheck disable=SC2319,SC2016  # "<condición>; tap_check $?" es el patrón de los tests (tap.sh)
# Ningún test le habla al Orca de verdad (#150): lib/checks.sh pone primero en el PATH un `orca` que falla y lo anota, y
# el test que lo llamó cuenta como fallido aunque haya salido con 0. Acá corre una copia de lib/checks.sh en un repo
# mínimo, con tests de mentira y un "Orca real" que también anota: nunca se usa el de verdad.
set -u
HERE="$(cd "$(dirname "$0")" && pwd)"; ROOT="$(dirname "$HERE")"
# shellcheck disable=SC1091  # tap.sh se carga en tiempo de ejecución
. "$ROOT/scripts/agents/tap.sh"
tap_begin "tests/test_checks_orca_real.sh"
TMP=$(cd "$(mktemp -d)" && pwd -P)
# shellcheck disable=SC2016  # se expande al salir, no ahora
tap_at_exit 'rm -rf "$TMP"'
export TMPDIR="$TMP/tmp" PYTHONPYCACHEPREFIX="$TMP/pycache"
R="$TMP/repo"; mkdir -p "$TMPDIR" "$R/bin" "$R/lib" "$R/tests" "$TMP/real" "$TMP/fake"
cp "$ROOT/lib/checks.sh" "$ROOT/lib/check_test_fns.py" "$R/lib/"
printf '#!/usr/bin/env bash\n' >"$R/bin/bk"
printf '#!/bin/sh\necho "$*" >>"%s/real.log"\necho "{}"\n' "$TMP" >"$TMP/real/orca"
printf '#!/bin/sh\necho "{}"\n' >"$TMP/fake/orca"
chmod +x "$TMP/real/orca" "$TMP/fake/orca"
out=""
run() { rm -f "$TMP/real.log"; tap_run out "$1" env PATH="$TMP/real:$PATH" ORCA_TERMINAL_HANDLE=term_mia BK_ORCA="$TMP/real/orca" bash "$R/lib/checks.sh"; }

printf 'orca terminal list >/dev/null 2>&1\nexit 0\n' >"$R/tests/test_llama.sh"
run 1
[[ "$out" == *"falló tests/test_llama.sh: llamó al Orca real (orca terminal list)"* ]]; tap_check $? "un test que llama al Orca real falla y los checks dicen cuál y qué pidió" "$out"
[ ! -e "$TMP/real.log" ]; tap_check $? "la llamada no llega al Orca real"

printf '"${BK_ORCA:-orca}" terminal list >/dev/null 2>&1\nexit 0\n' >"$R/tests/test_llama.sh"
run 1
[ ! -e "$TMP/real.log" ]; tap_check $? "BK_ORCA de quien corre los checks no les llega a los tests" "$out"

printf 'PATH="%s/fake:$PATH"\norca terminal list >/dev/null\n' "$TMP" >"$R/tests/test_llama.sh"
run 0
[[ "$out" == *"checks ok"* ]]; tap_check $? "un test con su propio Orca falso pasa" "$out"

printf '[ -z "${ORCA_TERMINAL_HANDLE:-}" ]\n' >"$R/tests/test_llama.sh"
run 0
[[ "$out" == *"checks ok"* ]]; tap_check $? "los tests no heredan la terminal de quien corre los checks" "$out"
n=$(find "$TMPDIR" -name 'bk-checks-orca.*' | wc -l | tr -d ' ')
[ "$n" = 0 ]; tap_check $? "los checks no dejan la carpeta del Orca que falla" "$n"

tap_done
