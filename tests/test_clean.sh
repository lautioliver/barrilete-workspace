#!/usr/bin/env bash
# shellcheck disable=SC2319,SC2016  # "<condición>; tap_check $?" es el patrón de los tests (tap.sh); las comillas simples se expanden al salir
# bk clean: cierra claude/codex/scripts de bk cuyo padre ya no existe y borra el estado de agentes de
# terminales cerradas; nunca toca lo que tiene padre vivo.
# Aislado: un ps falso que solo muestra los procesos de esta prueba (los del sistema no se pueden matar), un
# Orca falso con las terminales vivas, y HOME (y con él el estado de agentes) en un tmp.
set -u
HERE="$(cd "$(dirname "$0")" && pwd)"; ROOT="$(dirname "$HERE")"
# shellcheck disable=SC1091  # tap.sh se carga en tiempo de ejecución
. "$ROOT/scripts/agents/tap.sh"
tap_begin "tests/test_clean.sh"
trap - ERR   # los casos miran el código de salida de comandos que fallan a propósito
TMP=$(cd "$(mktemp -d)" && pwd -P)
PIDS=()
cleanup() { for p in "${PIDS[@]+"${PIDS[@]}"}"; do kill -9 "$p" 2>/dev/null; done; pkill -9 -f "$TMP/" 2>/dev/null; rm -rf "$TMP"; }
tap_at_exit cleanup
export HOME="$TMP/home"
export BK_STATE_DIR="$HOME/.cache/sketchybar/agents"   # bin/bk la pone igual a partir de HOME
mkdir -p "$HOME" "$BK_STATE_DIR" "$TMP/fake" "$TMP/bin"
REAL_PS=$(command -v ps)
printf '#!/bin/sh\n%s "$@" | grep -F "%s/"\nexit 0\n' "$REAL_PS" "$TMP" >"$TMP/fake/ps"
chmod +x "$TMP/fake/"*
# shellcheck source=/dev/null
. "$HERE/orca_fake.sh"; orca_fake "$TMP/fake"
export PATH="$TMP/fake:$PATH"
# Procesos con el nombre que bk mira: sleep con otro argv[0] (copiar el binario no sirve: macOS lo mata)
fake() { exec -a "$1" sleep 300; }   # corre en un & (subshell): el pid de $! es el del sleep
check_eq() { local r=0; [ "$1" = "$2" ] || r=1; tap_check "$r" "$3" "got '$1', want '$2'"; }   # el id es el tercero, literal
alive() { kill -0 "$1" 2>/dev/null && echo vivo || echo muerto; }
# Huérfano: lo lanza un subshell que se va enseguida, así queda con PPID 1
orphan() { ( fake "$1" </dev/null >/dev/null 2>&1 & echo $! >"$TMP/pid" ); cat "$TMP/pid"; }

O_CLAUDE=$(orphan "$TMP/bin/claude"); O_CODEX=$(orphan "$TMP/bin/codex")
O_OTHER=$(orphan "$TMP/bin/other")
fake "$TMP/bin/claude" </dev/null >/dev/null 2>&1 & LIVE=$!; disown
PIDS+=("$O_CLAUDE" "$O_CODEX" "$O_OTHER" "$LIVE")
sleep 0.3
check_eq "$("$REAL_PS" -o ppid= -p "$O_CLAUDE" | tr -d ' ')" 1 "el claude huérfano quedó con PPID 1 (si no, la prueba no prueba nada)"

echo '{"n": 1, "terminals": [{"handle": "term_1", "title": "", "worktreePath": "/p", "command": ""}]}' >"$OR_FAKE/state.json"
printf '{"pane": "term_1"}' >"$BK_STATE_DIR/vivo.json"
printf '{"pane": "term_9"}' >"$BK_STATE_DIR/muerto.json"
printf '{"pane": "t9"}' >"$BK_STATE_DIR/otra-app.json"
printf '{"cwd": "/x"}' >"$BK_STATE_DIR/sinpane.json"
: >"$BK_STATE_DIR/viejo.json.tmp"; touch -t 202001010000 "$BK_STATE_DIR/viejo.json.tmp"
: >"$BK_STATE_DIR/nuevo.json.tmp"

# Sin --yes solo muestra
out=$(bash "$ROOT/bin/bk" clean 2>&1); rc=$?
check_eq "$rc" 0 "bk clean sin --yes sale bien"
check_eq "$(grep -c "^ *$O_CLAUDE " <<<"$out")" 1 "muestra el claude huérfano"
check_eq "$(grep -c "^ *$O_CODEX " <<<"$out")" 1 "muestra el codex huérfano"
check_eq "$(grep -cE "^ *($LIVE|$O_OTHER) " <<<"$out")" 0 "no muestra el claude con padre vivo, ni other"
check_eq "$(grep -c 'muerto.json' <<<"$out")" 1 "muestra el estado de la terminal cerrada"
check_eq "$(alive "$O_CLAUDE")" vivo "sin --yes no cierra nada"
check_eq "$([ -f "$BK_STATE_DIR/muerto.json" ] && echo está)" está "sin --yes no borra nada"

# Si Orca no responde no se borra el estado de ninguna terminal (no se sabe cuáles viven)
echo siempre >"$OR_FAKE/list-falla"
out=$(bash "$ROOT/bin/bk" clean 2>&1)
[[ "$out" != *muerto.json* ]]; tap_check $? "si Orca no responde no da por cerrada ninguna terminal" "$out"
rm -f "$OR_FAKE/list-falla"

out=$(bash "$ROOT/bin/bk" clean --yes 2>&1); rc=$?
check_eq "$rc" 0 "bk clean --yes sale bien"
check_eq "$(alive "$O_CLAUDE")" muerto "cerró el claude huérfano"
check_eq "$(alive "$O_CODEX")" muerto "cerró el codex huérfano"
check_eq "$(alive "$LIVE")" vivo "el claude con padre vivo sigue"
check_eq "$(alive "$O_OTHER")" vivo "un huérfano que no es de bk sigue"
left=$(cd "$BK_STATE_DIR" && ls | tr '\n' ' ')
[ "$left" = "nuevo.json.tmp otra-app.json sinpane.json vivo.json " ]; tap_check $? "borra el estado de la terminal cerrada y el .tmp viejo; deja el resto, también el de una sesión fuera de Orca" "$left"

check_eq "$(bash "$ROOT/bin/bk" clean 2>&1)" "nada para limpiar" "la segunda vez no queda nada"
bash "$ROOT/bin/bk" clean --todo >/dev/null 2>&1; check_eq "$?" 2 "un argumento que no conoce es error"

# Qué reconoce como de bk: los scripts de lib salvo ghapp.py (keep se va solo); Chrome lanza su propio claude
check_eq "$(cd "$ROOT/lib" && python3 -c '
import clean, os
L = os.path.join(clean.WS, "lib")
for c in ["/opt/x/Python " + L + "/monitor.py", "python3 " + L + "/ghapp.py keep d", "claude --chrome-native-host",
          "/usr/bin/python3 /otro/lib/monitor.py", "/x/codex exec"]:
    print(clean.what(c))
' | tr '\n' ' ')" "bk monitor.py None None None codex " "what() distingue lo de bk"

tap_done
