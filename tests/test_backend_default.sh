#!/usr/bin/env bash
# shellcheck disable=SC2319,SC2016  # "<condición>; tap_check $?" es el patrón de los tests (tap.sh); el python -c va entre comillas simples a propósito
# El backend por defecto (#153): sin BK_BACKEND ni ~/.config/bk/backend, bk usa Orca; sin el comando `orca`, tmux y
# lo avisa en una línea. bin/bk, lib/agents.py y lib/context_hook.py tienen que decidir lo mismo. HOME en una carpeta
# temporal y un `orca` falso: no abre Orca ni tmux.
set -u
HERE="$(cd "$(dirname "$0")" && pwd)"; ROOT="$(dirname "$HERE")"
# shellcheck disable=SC1091  # tap.sh se carga en tiempo de ejecución
. "$ROOT/scripts/agents/tap.sh"
tap_begin "tests/test_backend_default.sh"
TMP=$(cd "$(mktemp -d)" && pwd -P)
tap_at_exit 'rm -rf "$TMP"'
unset BK_BACKEND BK_TEST_STRICT BK_TEST_REAL_HOME TMUX TMUX_PANE HC_TERMINAL_ID ORCA_TERMINAL_HANDLE
export HOME="$TMP/home" PYTHONPYCACHEPREFIX="$TMP/pycache" BK_NO_WARM=1
mkdir -p "$HOME" "$TMP/fake"
printf '#!/bin/sh\nexit 0\n' >"$TMP/fake/orca"; chmod +x "$TMP/fake/orca"
WITH="$TMP/fake/orca"; WITHOUT="$TMP/fake/no-hay-orca"
out=""
last() { printf '%s' "${1##*$'\n'}"; }

# Con orca y sin config: Orca, y sin avisos
tap_run out 0 env BK_ORCA="$WITH" "$ROOT/bin/bk" backend
[ "$out" = orca ]; tap_check $? "bk sin config y con orca usa Orca" "$out"
tap_run out 0 env BK_ORCA="$WITH" python3 -c 'import sys; sys.path.insert(0, sys.argv[1]); import agents; print(agents.backend())' "$ROOT/lib"
[ "$out" = orca ]; tap_check $? "lib/agents.py sin config y con orca usa Orca" "$out"
tap_run out 0 env BK_ORCA="$WITH" python3 -c 'import sys; sys.path.insert(0, sys.argv[1]); import context_hook as C; print(C.next_chat())' "$ROOT/lib"
[ "$out" = "en un chat nuevo con su resumen (bk handoff)" ]; tap_check $? "lib/context_hook.py sin config y con orca usa Orca" "$out"

# Sin el comando orca: tmux, y bk avisa una vez, en una línea
tap_run out 0 env BK_ORCA="$WITHOUT" "$ROOT/bin/bk" backend
[ "$(last "$out")" = tmux ]; tap_check $? "bk sin config y sin orca usa tmux" "$out"
n=$(printf '%s\n' "$out" | awk 'END {print NR}')
[ "$n" = 2 ]; tap_check $? "bk sin orca avisa en una sola línea" "$n líneas: $out"
[[ "$out" == *orca* ]]; tap_check $? "el aviso de bk sin orca nombra a orca" "$out"
tap_run out 0 env BK_ORCA="$WITHOUT" "$ROOT/bin/bk" backend
[ "$out" = tmux ]; tap_check $? "bk sin orca no repite el aviso en la llamada siguiente" "$out"
tap_run out 0 env BK_ORCA="$WITH" "$ROOT/bin/bk" backend
tap_run out 0 env BK_ORCA="$WITHOUT" "$ROOT/bin/bk" backend
[ "$(printf '%s\n' "$out" | awk 'END {print NR}')" = 2 ]; tap_check $? "con orca de vuelta, bk vuelve a avisar si desaparece" "$out"
tap_run out 0 env BK_ORCA="$WITHOUT" python3 -c 'import sys; sys.path.insert(0, sys.argv[1]); import agents; print(agents.backend())' "$ROOT/lib"
[ "$out" = tmux ]; tap_check $? "lib/agents.py sin config y sin orca usa tmux" "$out"
tap_run out 0 env BK_ORCA="$WITHOUT" python3 -c 'import sys; sys.path.insert(0, sys.argv[1]); import context_hook as C; print(C.next_chat())' "$ROOT/lib"
[ "$out" = "en un chat nuevo (alt+n)" ]; tap_check $? "lib/context_hook.py sin config y sin orca usa tmux" "$out"

# Lo que la persona fijó manda, haya o no orca; y sin avisar
for b in tmux herdr; do
  mkdir -p "$HOME/.config/bk"; echo "$b" >"$HOME/.config/bk/backend"
  tap_run out 0 env BK_ORCA="$WITH" "$ROOT/bin/bk" backend
  [ "$out" = "$b" ]; tap_check $? "bk backend $b en la config manda sobre el default" "$out"
  tap_run out 0 env BK_ORCA="$WITH" python3 -c 'import sys; sys.path.insert(0, sys.argv[1]); import agents; print(agents.backend())' "$ROOT/lib"
  [ "$out" = "$b" ]; tap_check $? "lib/agents.py: la config $b manda sobre el default" "$out"
  tap_run out 0 env BK_ORCA="$WITHOUT" "$ROOT/bin/bk" backend
  [ "$out" = "$b" ]; tap_check $? "bk con la config $b y sin orca no avisa nada" "$out"
done
rm "$HOME/.config/bk/backend"
tap_run out 0 env BK_BACKEND=tmux BK_ORCA="$WITH" "$ROOT/bin/bk" backend
[ "$out" = tmux ]; tap_check $? "BK_BACKEND=tmux manda sobre el default" "$out"

# Con BK_TEST_STRICT=1 el default sigue sin valer (#150): sale con 3
tap_run out 3 env BK_TEST_STRICT=1 BK_ORCA="$WITH" "$ROOT/bin/bk" backend
[ "$TAP_RC" = 3 ]; tap_check $? "con BK_TEST_STRICT=1 el default de Orca no se usa" "rc=$TAP_RC: $out"

tap_done
