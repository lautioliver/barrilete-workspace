#!/usr/bin/env bash
# shellcheck disable=SC2319,SC2016  # "<condición>; tap_check $?" es el patrón de los tests (tap.sh)
# lib/checks.sh (#167): los tests no heredan BK_STATE_DIR (bin/bk lo exporta con el estado real) y, si uno falla, su
# salida completa queda en un archivo que checks.sh nombra; si pasa, no queda nada. Corre una copia de checks.sh
# sobre tests falsos en una carpeta temporal: no toca el estado real ni los tests del repo.
set -u
HERE="$(cd "$(dirname "$0")" && pwd)"; ROOT="$(dirname "$HERE")"
# shellcheck disable=SC1091  # tap.sh se carga en tiempo de ejecución
. "$ROOT/scripts/agents/tap.sh"
tap_begin "tests/test_checks_aislados.sh"
TMP=$(cd "$(mktemp -d)" && pwd -P)
tap_at_exit 'rm -rf "$TMP"'
export BK_BACKEND=tmux
mkdir -p "$TMP/lib" "$TMP/tests" "$TMP/tmpdir"
cp "$ROOT/lib/checks.sh" "$ROOT/lib/check_test_fns.py" "$TMP/lib/"
out=""

# Un test que anota la variable que recibe y pasa
cat >"$TMP/tests/test_ok.sh" <<'T'
#!/usr/bin/env bash
echo "estado=[${BK_STATE_DIR-sin}]" >"$(dirname "$0")/vio.txt"
echo "salida del que pasa"
T
tap_run out 0 env BK_STATE_DIR=/real/estado TMPDIR="$TMP/tmpdir" bash "$TMP/lib/checks.sh"
[ "$TAP_RC" = 0 ]; tap_check $? "checks.sh pasa con un test que pasa" "rc=$TAP_RC: $out"
[ "$(cat "$TMP/tests/vio.txt")" = "estado=[sin]" ]; tap_check $? "el test no recibe BK_STATE_DIR de quien llama" "vio: $(cat "$TMP/tests/vio.txt")"
[ -z "$(find "$TMP/tmpdir" -name '*.log')" ]; tap_check $? "si todo pasa no queda ningún archivo de salida" "quedó: $(find "$TMP/tmpdir" -name '*.log')"

# Un test que falla con salida en stdout y en stderr
cat >"$TMP/tests/test_mal.sh" <<'T'
#!/usr/bin/env bash
echo "caso 4 roto: salida uno"
echo "error dos" >&2
exit 1
T
tap_run out 1 env TMPDIR="$TMP/tmpdir" bash "$TMP/lib/checks.sh"
[ "$TAP_RC" = 1 ]; tap_check $? "checks.sh falla con un test que falla" "rc=$TAP_RC: $out"
log=$(printf '%s\n' "$out" | sed -n 's/^falló tests\/test_mal.sh.* \(\/[^ ]*\)$/\1/p' | head -1)
[ -n "$log" ] && [ -f "$log" ]; tap_check $? "checks.sh dice en qué archivo quedó la salida del que falla" "out: $out"
txt=""; [ -f "$log" ] && txt=$(cat "$log")
[[ "$txt" == *"caso 4 roto: salida uno"* ]]; tap_check $? "el archivo tiene la salida estándar del test" "log=$log"
[[ "$txt" == *"error dos"* ]]; tap_check $? "el archivo tiene el error estándar del test" "log=$log"
[ "$(find "$TMP/tmpdir" -name '*.log' | wc -l | tr -d ' ')" = 1 ]; tap_check $? "solo queda el archivo del test que falló" "$(find "$TMP/tmpdir" -name '*.log')"
tap_done
