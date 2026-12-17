#!/usr/bin/env bash
# shellcheck disable=SC2319,SC2016  # "<condición>; tap_check $?" es el patrón de los tests (tap.sh); el python -c va entre comillas simples a propósito
# Ningún test corre con el backend por defecto (#150): lib/checks.sh exporta BK_TEST_STRICT=1 y no fija BK_BACKEND,
# y con BK_TEST_STRICT=1, sin BK_BACKEND ni ~/.config/bk/backend, bk y lib/agents.py salen con 3 y lo dicen.
# Así un test que se olvida de fijar su backend falla en los checks en vez de usar el de por defecto (Orca, #153),
# que abriría o cerraría terminales de verdad. HOME en un directorio temporal; no lanza nada.
set -u
HERE="$(cd "$(dirname "$0")" && pwd)"; ROOT="$(dirname "$HERE")"
# shellcheck disable=SC1091  # tap.sh se carga en tiempo de ejecución
. "$ROOT/scripts/agents/tap.sh"
tap_begin "tests/test_backend_explicito.sh"
TMP=$(cd "$(mktemp -d)" && pwd -P)
tap_at_exit 'rm -rf "$TMP"'
export BK_BACKEND=tmux HOME="$TMP/home" PYTHONPYCACHEPREFIX="$TMP/pycache"
mkdir -p "$HOME"
out=""

tap_run out 3 env -u BK_BACKEND BK_TEST_STRICT=1 "$ROOT/bin/bk" backend
[ "$TAP_RC" = 3 ]; tap_check $? "bk sin backend con BK_TEST_STRICT sale con 3" "rc=$TAP_RC: $out"
[[ "$out" == *BK_BACKEND* ]]; tap_check $? "bk sin backend con BK_TEST_STRICT dice que falta BK_BACKEND" "$out"

tap_run out 0 env BK_TEST_STRICT=1 "$ROOT/bin/bk" backend
[ "$out" = tmux ]; tap_check $? "bk con BK_BACKEND y BK_TEST_STRICT usa ese backend" "$out"

mkdir -p "$HOME/.config/bk"; echo herdr >"$HOME/.config/bk/backend"
tap_run out 0 env -u BK_BACKEND BK_TEST_STRICT=1 "$ROOT/bin/bk" backend
[ "$out" = herdr ]; tap_check $? "bk con ~/.config/bk/backend no necesita BK_BACKEND" "$out"
rm "$HOME/.config/bk/backend"

printf '#!/bin/sh\nexit 0\n' >"$TMP/orca"; chmod +x "$TMP/orca"
tap_run out 0 env -u BK_BACKEND -u BK_TEST_STRICT BK_ORCA="$TMP/orca" "$ROOT/bin/bk" backend
[ "$out" = orca ]; tap_check $? "bk sin BK_TEST_STRICT sigue con el backend por defecto (Orca)" "$out"

# El HOME real de quien corre los checks (BK_TEST_REAL_HOME): su ~/.config/bk/backend no cuenta, es el de verdad
mkdir -p "$HOME/.config/bk"; echo herdr >"$HOME/.config/bk/backend"
tap_run out 3 env -u BK_BACKEND BK_TEST_STRICT=1 BK_TEST_REAL_HOME="$HOME" "$ROOT/bin/bk" backend
[ "$TAP_RC" = 3 ]; tap_check $? "bk con BK_TEST_STRICT no usa la config del HOME real" "rc=$TAP_RC: $out"
tap_run out 3 env -u BK_BACKEND BK_TEST_STRICT=1 BK_TEST_REAL_HOME="$HOME" python3 -c 'import sys; sys.path.insert(0, sys.argv[1]); import agents; print(agents.backend())' "$ROOT/lib"
[ "$TAP_RC" = 3 ]; tap_check $? "lib/agents.py con BK_TEST_STRICT no usa la config del HOME real" "rc=$TAP_RC: $out"
tap_run out 0 env -u BK_BACKEND BK_TEST_STRICT=1 BK_TEST_REAL_HOME="$TMP/otro" "$ROOT/bin/bk" backend
[ "$out" = herdr ]; tap_check $? "bk con BK_TEST_STRICT lee la config de un HOME de test" "$out"
rm "$HOME/.config/bk/backend"

tap_run out 3 env -u BK_BACKEND BK_TEST_STRICT=1 python3 -c 'import sys; sys.path.insert(0, sys.argv[1]); import agents; print(agents.backend())' "$ROOT/lib"
[ "$TAP_RC" = 3 ]; tap_check $? "lib/agents.py sin backend con BK_TEST_STRICT sale con 3" "rc=$TAP_RC: $out"
tap_run out 0 env BK_TEST_STRICT=1 python3 -c 'import sys; sys.path.insert(0, sys.argv[1]); import agents; print(agents.backend())' "$ROOT/lib"
[ "$out" = tmux ]; tap_check $? "lib/agents.py con BK_BACKEND y BK_TEST_STRICT usa ese backend" "$out"

n=$(awk '/^[[:space:]]*export[[:space:]].*BK_TEST_STRICT=1/ {c++} END {print c + 0}' "$ROOT/lib/checks.sh")
[ "$n" = 1 ]; tap_check $? "lib/checks.sh corre los tests con BK_TEST_STRICT=1" "$n líneas"
n=$(awk '/^[[:space:]]*export[[:space:]].*BK_BACKEND=/ {c++} END {print c + 0}' "$ROOT/lib/checks.sh")
[ "$n" = 0 ]; tap_check $? "lib/checks.sh no les fija BK_BACKEND a los tests" "$n líneas"
n=$(awk '/^[[:space:]]*export[[:space:]].*BK_TEST_REAL_HOME="\$HOME"/ {c++} END {print c + 0}' "$ROOT/lib/checks.sh")
[ "$n" = 1 ]; tap_check $? "lib/checks.sh le dice a bk cuál es el HOME real" "$n líneas"

tap_done
