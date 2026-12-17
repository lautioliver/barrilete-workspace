#!/usr/bin/env bash
# shellcheck disable=SC2319,SC2164,SC2016  # "<condición>; tap_check $?" es el patrón de los tests (tap.sh); si cd falla, la trampa ERR de tap.sh corta la corrida
# El resto de bk con Orca (#155): las cuentas, los avisos, el renovador del bot, la terminal rápida y lo que es solo de
# tmux o de Herdr (riel, tira, machines…), que con Orca tiene que decir que no está. Aislado como tests/test_orca.sh: HOME y
# estado en una carpeta temporal, el `orca` falso (tests/orca_fake.py) y tmux, gh y hc que fallan y anotan. No abre Orca ni tmux.
# bkr corre el bk del repo y deja su estado de salida en la última línea ("rc=N"): así un bk que falla es un caso fallido.
set -u
HERE="$(cd "$(dirname "$0")" && pwd)"; ROOT="$(dirname "$HERE")"
# shellcheck disable=SC1091  # tap.sh se carga en tiempo de ejecución
. "$ROOT/scripts/agents/tap.sh"
tap_begin "tests/test_orca_resto.sh"
TMP=$(cd "$(mktemp -d /tmp/bkor.XXXXXX)" && pwd -P)
tap_at_exit 'rm -rf "$TMP" 2>/dev/null || { sleep 2; rm -rf "$TMP"; }'
unset TMUX TMUX_PANE HC_TERMINAL_ID ORCA_TERMINAL_HANDLE BK_ACCOUNT BK_ACCOUNT_CLAUDE BK_ACCOUNT_CODEX BK_TASK_DIR BK_PROJECT BK_TMP_ROOT TMPDIR \
      GH_CONFIG_DIR BK_WS_NAME BK_CHAT_PROVIDER CLAUDE_CONFIG_DIR CODEX_HOME BK_ACCOUNTS_DIR BK_HC
export BK_BACKEND=orca HOME="$TMP/h" XDG_STATE_HOME="$TMP/state" BK_FORCE=1 BK_BOT=0 BK_NO_WARM=1 OR_FAKE="$TMP/orca" \
       BK_HANDOFF_DIR="$TMP/handoffs" BK_CHAT_PROVIDER=cc PYTHONPYCACHEPREFIX="$TMP/pycache" \
       BK_CLAUDE_MAIN="$TMP/h/.claude" BK_CODEX_MAIN="$TMP/h/.codex"
mkdir -p "$HOME/.claude" "$HOME/.codex" "$TMP/fake" "$OR_FAKE" "$BK_HANDOFF_DIR"
printf '#!/bin/sh\nexec python3 "%s/orca_fake.py" "$@"\n' "$HERE" >"$TMP/fake/orca"
printf '#!/bin/sh\n[ "$1 $2" = "auth status" ] && echo "{\\"loggedIn\\": true}"\nexit 0\n' >"$TMP/fake/claude"
printf '#!/bin/sh\n[ "$1 $2" = "login status" ] && { echo "Logged in"; exit 0; }\nexit 0\n' >"$TMP/fake/codex"
for b in tmux gh hc; do printf '#!/bin/sh\necho "%s $*" >> "%s/otros.log"\nexit 4\n' "$b" "$TMP" >"$TMP/fake/$b"; done
# un python3 que, para el renovador del bot, no llama a GitHub: whoami contesta, ghconfig no hace nada y keep se anota
PY=$(command -v python3)
cat >"$TMP/fake/python3" <<SH
#!/bin/sh
case "\$*" in
  *ghapp.py*whoami*) echo "bk-bot bot@example.com" ;;
  *ghapp.py*ghconfig*) ;;
  *ghapp.py*keep*) echo "\$*" >> "$TMP/keep.log" ;;
  *) exec "$PY" "\$@" ;;
esac
SH
printf '#!/bin/sh\nPATH="%s/fake:$PATH" "%s/bin/bk" "$@" 2>&1\necho "rc=$?"\n' "$TMP" "$ROOT" >"$TMP/bkr"
# bko: lo mismo, pero con stdout y stderr separados (el stderr va a $TMP/err): para lo que tiene que salir por uno solo
printf '#!/bin/sh\nPATH="%s/fake:$PATH" exec "%s/bin/bk" "$@" 2>"%s/err"\n' "$TMP" "$ROOT" "$TMP" >"$TMP/bko"
chmod +x "$TMP/fake"/* "$TMP/bkr" "$TMP/bko"; : >"$TMP/otros.log"; : >"$TMP/keep.log"
REG="$HOME/.cache/bk/orca/terminals.json"
mkdir -p "${REG%/*}"; echo '{}' >"$REG"; : >"$OR_FAKE/log"
# shellcheck disable=SC2329  # se usan en las descripciones y las comparaciones
log() { cat "$OR_FAKE/log"; }
cnt() { awk -v p="$1" 'index($0, p) == 1 {c++} END {print c + 0}' "$OR_FAKE/log"; }
last() { awk -v p="$1" 'index($0, p) == 1 {l = $0} END {print l}' "$OR_FAKE/log"; }
# shellcheck disable=SC2001  # un sed de ANSI: el patrón con ${//} no escribe un escape
plain() { sed 's/\x1b\[[0-9;]*m//g' <<<"$1"; }
tmux_calls() { awk '$1 == "tmux" || $1 == "hc" {c++} END {print c + 0}' "$TMP/otros.log"; }
A="$XDG_STATE_HOME/bk/accounts"
out=""

REPO="$TMP/proj"
tap_run out 0 git init -q -b main "$REPO"
tap_run out 0 git -C "$REPO" -c user.email=t@t -c user.name=t commit -q --allow-empty -m init
tap_run out 0 git -C "$REPO" remote add origin https://github.com/o/proj.git
tap_run out 0 git -C "$REPO" worktree add -q -b rama "$TMP/proj-wt/rama" main
tap_run out 0 python3 "$ROOT/lib/accounts.py" new claude trabajo
tap_run out 0 python3 "$ROOT/lib/accounts.py" new codex cx
cd "$REPO"

# --- bk account: con Orca la cuenta va con el espacio del proyecto, como en Herdr ---
tap_run out 0 "$TMP/bkr" account use trabajo
sp=$(python3 "$ROOT/lib/accounts.py" space proj claude)
[[ "$out" == *"rc=0" ]] && [ "$sp" = trabajo ]; tap_check $? "account use: con Orca la anota en el espacio del proyecto" "$sp | $out"
[ "$(tmux_calls)" = 0 ]; tap_check $? "account use: con Orca no llama a tmux" "$(cat "$TMP/otros.log")"
tap_run out 0 "$TMP/bkr" account
[[ "$(plain "$out")" == *"en el espacio proj: claude trabajo · codex default"* ]]; tap_check $? "account: dice la cuenta del espacio" "$out"
tap_run out 0 "$TMP/bkr" account --json
[[ "$out" == *"rc=0" ]]; tap_check $? "account --json: anda con Orca" "$out"
tap_run out 0 "$TMP/bkr" account use trabajo --relaunch
[[ "$out" == *"rc=0" && "$out" == *"Orca"* ]]; tap_check $? "account use --relaunch: con Orca dice que el chat sigue con la anterior hasta relanzarlo" "$out"
# un chat nuevo sale con la cuenta del espacio
tap_run out 0 "$TMP/bkr" chat
create=$(last "terminal create")
[[ "$create" == *"CLAUDE_CONFIG_DIR=$A/trabajo"* ]]; tap_check $? "chat: sale con la cuenta del espacio" "$create | $out"
acct=$(jq -r 'to_entries[0].value.account // ""' "$REG")
[ "$acct" = trabajo ]; tap_check $? "chat: el registro anota la cuenta" "$(cat "$REG")"
tap_run out 0 "$TMP/bkr" account use default
sp=$(python3 "$ROOT/lib/accounts.py" space proj claude)
[[ "$out" == *"rc=0" ]] && [ -z "$sp" ]; tap_check $? "account use default: el espacio vuelve a la de siempre" "$sp | $out"
# con una de Codex: la de Claude (macOS) cambia el llavero de verdad
tap_run out 0 "$TMP/bkr" account use cx --global
g=$(python3 "$ROOT/lib/accounts.py" global codex)
[[ "$out" == *"rc=0" ]] && [ "$g" = cx ] && [ "$(tmux_calls)" = 0 ]; tap_check $? "account use --global: toda la máquina, sin tmux" "$g | $out"

tap_run out 0 "$TMP/bkr" account use cx --global --relaunch
[[ "$out" == *"rc=0" && "$out" == *"con Orca bk no relanza chats"* ]]; tap_check $? "account use --global --relaunch: con Orca dice que no relanza y los abiertos siguen con la anterior" "$out"
[ "$(tmux_calls)" = 0 ]; tap_check $? "account use --global --relaunch: con Orca no llama a tmux" "$(cat "$TMP/otros.log")"

# --- bk _notice: Orca no tiene avisos propios, el aviso sale por la terminal ---
tap_run out 0 "$TMP/bkr" _notice "Ramas limpias" "se borraron 3" success
[[ "$out" == *"Ramas limpias"* && "$out" == *"se borraron 3"* && "$out" == *"rc=0" ]]; tap_check $? "_notice: con Orca imprime el aviso en la terminal" "$out"
tap_run out 0 "$TMP/bko" _notice "Ramas limpias" "se borraron 3" success
err=$(cat "$TMP/err")
[ -z "$out" ]; tap_check $? "_notice: el aviso no sale por stdout (no ensucia una tubería)" "stdout '$out'"
[[ "$err" == *"Ramas limpias"* && "$err" == *"se borraron 3"* ]]; tap_check $? "_notice: el aviso sale por stderr" "stderr '$err'"

# --- el renovador del bot: suelto de la terminal, sin el server de tmux ---
tap_run out 0 env BK_BOT=1 "$TMP/bkr" _botenv "$REPO"
[[ "$out" == *"GH_CONFIG_DIR="* ]]; tap_check $? "bot: con Orca arma el entorno del bot" "$out"
for _ in $(seq 30); do [ -s "$TMP/keep.log" ] && break; sleep 0.1; done
n=$(awk 'END {print NR}' "$TMP/keep.log")
[ "$n" = 1 ]; tap_check $? "bot: el renovador se lanza suelto con nohup (una vez)" "$(cat "$TMP/keep.log")"
[ "$(tmux_calls)" = 0 ]; tap_check $? "bot: con Orca no usa tmux run-shell" "$(cat "$TMP/otros.log")"

# --- bk term: la terminal rápida es una terminal de Orca en el workspace de esa carpeta ---
: >"$OR_FAKE/log"
tap_run out 0 "$TMP/bkr" term
c=$(last "terminal create")
[[ "$c" == "terminal create --worktree path:$REPO --title term"* && "$out" == *"rc=0" ]]; tap_check $? "term: abre una terminal de Orca en el workspace de la carpeta" "$c | $out"
k=$(jq -r 'to_entries[] | select(.value.kind == "term") | .value.dir' "$REG")
[ "$k" = "$REPO" ]; tap_check $? "term: la anota en el registro de bk" "$(cat "$REG")"
tap_run out 0 "$TMP/bkr" term
[ "$(cnt "terminal create")" = 1 ] && [ "$(cnt "terminal focus")" -ge 1 ]; tap_check $? "term: la segunda vez muestra la que ya hay, no abre otra" "$(log)"
tap_run out 0 "$TMP/bkr" term "$TMP/proj-wt/rama"
c=$(last "terminal create")
[[ "$c" == "terminal create --worktree path:$TMP/proj-wt/rama --title term"* ]]; tap_check $? "term DIR: la de un worktree va en el workspace de ese worktree" "$c | $out"
w=$(jq -r '[.[] | select(.kind == "term") | .win] | unique | length' "$REG")
[ "$w" = 2 ]; tap_check $? "term: cada carpeta tiene su propio nombre de ventana en el registro" "$(cat "$REG")"
[ "$(tmux_calls)" = 0 ]; tap_check $? "term: con Orca no llama a tmux" "$(cat "$TMP/otros.log")"

# la carpeta que Orca no conoce como workspace (una subcarpeta del proyecto): la terminal abre en el del proyecto y un cd la lleva
mkdir -p "$REPO/sub"
echo "$REPO/sub" >"$OR_FAKE/reject"; : >"$OR_FAKE/log"
tap_run out 0 "$TMP/bkr" term "$REPO/sub"
[[ "$out" == *"rc=0" ]]; tap_check $? "term subcarpeta: sale con 0 aunque Orca no conozca la carpeta" "$out"
[ "$(cnt "terminal create")" = 2 ] && [ "$(last "terminal create")" = "terminal create --worktree path:$REPO --title term --json" ]; tap_check $? "term subcarpeta: reintenta la terminal en el workspace del proyecto" "$(log)"
sent=$(last "terminal send")
[[ "$sent" == "terminal send --terminal "*"--text cd '$REPO/sub' --enter"* ]]; tap_check $? "term subcarpeta: le manda el cd a la subcarpeta" "$sent"
row=$(jq -c '[.[] | select(.kind == "term" and .dir == "'"$REPO/sub"'")][0] | [.win, .wt]' "$REG")
[ "$row" = "[\"term-proj-sub\",\"$REPO\"]" ]; tap_check $? "term subcarpeta: el registro anota la carpeta y el workspace del proyecto" "$row | $(cat "$REG")"
: >"$OR_FAKE/reject"
# el registro roto: la terminal que abrió se cierra, no queda una sin anotar
mkdir -p "$REPO/sub2"; cp "$REG" "$TMP/reg.bak"; echo 'esto no es json' >"$REG"; : >"$OR_FAKE/log"
tap_run out 0 "$TMP/bkr" term "$REPO/sub2"
[[ "$out" == *"registro de bk"* && "$out" == *"rc=1" ]]; tap_check $? "term con el registro roto: avisa y sale con 1" "$out"
[ "$(cnt "terminal close")" = 1 ]; tap_check $? "term con el registro roto: cierra la terminal que abrió" "$(log)"
cp "$TMP/reg.bak" "$REG"

# --- bk revive y Enter sobre una sesión cerrada (bk s): con Orca no hay a dónde retomarla, no caen en tmux ---
mkdir -p "$HOME/.cache/bk"
printf '{"deadbeef-0000": {"cwd": "%s", "pane": "", "state": "", "at": %s, "why": "cerrada"}}' "$REPO" "$(date +%s)" >"$HOME/.cache/bk/dead.json"
: >"$TMP/otros.log"
tap_run out 0 "$TMP/bkr" revive
[[ "$out" == *"con Orca"* && "$out" == *"rc=1" ]]; tap_check $? "revive: con Orca dice que no existe y sale con 1" "$out"
[ "$(awk '$2 ~ /^(new-session|new-window|respawn-pane)$/ {c++} END {print c + 0}' "$TMP/otros.log")" = 0 ]; tap_check $? "revive: con Orca no abre nada en tmux" "$(cat "$TMP/otros.log")"
grep -q deadbeef "$HOME/.cache/bk/dead.json"; tap_check $? "revive: con Orca la lista de chats muertos queda como estaba" "$(cat "$HOME/.cache/bk/dead.json")"
: >"$TMP/otros.log"
tap_run out 0 env PATH="$TMP/fake:$PATH" python3 -I -c 'import sys; sys.path.insert(0, sys.argv[1]); import sessions; print(sessions.open_row({"sid": "deadbeef-0000", "cwd": sys.argv[2], "proj": "proj"}))' "$ROOT/lib" "$REPO"
[[ "$out" == *"Orca"* && "$out" == *", None)" ]]; tap_check $? "bk s: Enter sobre una sesión cerrada con Orca da el error y ningún paso" "$out"
[ "$(awk '$2 ~ /^(new-session|new-window|respawn-pane)$/ {c++} END {print c + 0}' "$TMP/otros.log")" = 0 ]; tap_check $? "bk s: Enter sobre una sesión cerrada con Orca no abre nada en tmux" "$(cat "$TMP/otros.log")"

# --- lo que es solo de tmux o de Herdr dice que con Orca no está ---
for c in rail sidebar _nth _ids _layout _agent _footer _model _style; do
  tap_run out 0 "$TMP/bkr" "$c"
  [[ "$out" == *"con Orca"* && "$out" == *"rc=1" ]]; tap_check $? "tmux-only: con Orca dice que no está y sale con 1" "$c | $out"
done
tap_run out 0 "$TMP/bkr" machines sync
[[ "$out" == *"Herdr"* && "$out" == *"Orca"* && "$out" == *"rc=1" ]]; tap_check $? "machines: con Orca dice que es de Herdr y sale con 1" "$out"
tap_run out 0 "$TMP/bkr" ws
[[ "$out" == *"bk open"* && "$out" == *"rc=1" ]]; tap_check $? "ws: con Orca dice que el workspace es de tmux y manda a bk open" "$out"
[ "$(tmux_calls)" = 0 ]; tap_check $? "tmux-only, machines y ws: con Orca no llaman a tmux ni a hc" "$(cat "$TMP/otros.log")"

tap_done
