#!/usr/bin/env bash
# shellcheck disable=SC2319  # "<condición>; tap_check $?" es el patrón de los tests (tap.sh)
# Orca colgada (no responde): lib/agents.py la espera una sola vez por corrida, no una por terminal. Un orca falso que
# duerme y cuenta las veces que lo llamaron; nada toca el Orca real.
set -u
HERE="$(cd "$(dirname "$0")" && pwd)"; ROOT="$(dirname "$HERE")"
# shellcheck disable=SC1091  # tap.sh se carga en tiempo de ejecución
. "$ROOT/scripts/agents/tap.sh"
tap_begin "tests/test_orca_colgada.sh"
TMP=$(cd "$(mktemp -d)" && pwd -P)
# shellcheck disable=SC2016  # se expande al salir, no ahora
tap_at_exit 'rm -rf "$TMP"'
export HOME="$TMP/home" PYTHONPYCACHEPREFIX="$TMP/pycache" PYTHONPATH="$ROOT/lib"; mkdir -p "$HOME"
: >"$TMP/calls"; : >"$TMP/ok-calls"
printf '#!/bin/sh\necho x >>"%s/calls"\nexec sleep 5\n' "$TMP" >"$TMP/orca"
printf '#!/bin/sh\necho x >>"%s/ok-calls"\necho "{}"\n' "$TMP" >"$TMP/orca-ok"
chmod +x "$TMP/orca" "$TMP/orca-ok"
out=""

tap_run out 0 env BK_ORCA="$TMP/orca" python3 -c 'import agents as AG
print(repr(AG.sh(AG.OR_BIN, "terminal", "list", timeout=1)), repr(AG.sh(AG.OR_BIN, "terminal", "read", timeout=1)))'
n=$(awk 'END {print NR}' "$TMP/calls")
[ "$out $n" = "'' '' 1" ]; tap_check $? "orca colgada: la primera llamada vence y las demás no la esperan" "$out · $n llamadas"
tap_run out 0 env BK_ORCA="$TMP/orca" python3 -c 'import agents as AG
AG.sh(AG.OR_BIN, "terminal", "list", timeout=1); print(AG.sh("echo", "sigue").strip())'
[ "$out" = sigue ]; tap_check $? "orca colgada: los comandos que no son orca siguen andando" "$out"
tap_run out 0 env BK_ORCA="$TMP/orca-ok" python3 -c 'import agents as AG
print(AG.sh(AG.OR_BIN, "terminal", "list").strip(), AG.sh(AG.OR_BIN, "terminal", "list").strip())'
n=$(awk 'END {print NR}' "$TMP/ok-calls")
[ "$out $n" = "{} {} 2" ]; tap_check $? "orca que responde: cada llamada le llega" "$out · $n llamadas"

tap_done
