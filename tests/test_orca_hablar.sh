#!/usr/bin/env bash
# shellcheck disable=SC2319,SC2164,SC2016  # tap_at_exit expande al salir; "<condición>; tap_check $?" es el patrón de los tests (tap.sh); si cd falla, la trampa ERR de tap.sh corta la corrida
# Hablar con los agentes de Orca (#156): bk say (también encolado mientras trabaja), peek, watch, review y fix sobre
# `orca terminal read|send|focus|create`. Aislado como tests/test_orca.sh: HOME y estado en una carpeta temporal, el
# `orca` falso (tests/orca_fake.py) y tmux que falla y anota. gh responde solo `pr view` (la rama del PR) y anota.
# bk corre desde una copia con human_cli y human_confirm de mentira: la confirmación real es de una persona (#57).
set -u
HERE="$(cd "$(dirname "$0")" && pwd)"; ROOT="$(dirname "$HERE")"
# shellcheck disable=SC1091  # tap.sh se carga en tiempo de ejecución
. "$ROOT/scripts/agents/tap.sh"
tap_begin "tests/test_orca_hablar.sh"
TMP=$(cd "$(mktemp -d /tmp/bkoh.XXXXXX)" && pwd -P)
tap_at_exit 'rm -rf "$TMP" 2>/dev/null || { sleep 2; rm -rf "$TMP"; }'
unset TMUX TMUX_PANE HC_TERMINAL_ID ORCA_TERMINAL_HANDLE BK_ACCOUNT BK_ACCOUNT_CLAUDE BK_TASK_DIR BK_PROJECT BK_TMP_ROOT TMPDIR GH_CONFIG_DIR
export BK_BACKEND=orca HOME="$TMP/h" XDG_STATE_HOME="$TMP/state" BK_FORCE=1 BK_BOT=0 BK_NO_WARM=1 OR_FAKE="$TMP/orca" \
       PYTHONPYCACHEPREFIX="$TMP/pycache" BK_TEST_STRICT=1 BK_REMOTE=0 BK_CONFIRM_LOG="$TMP/confirm.log"
mkdir -p "$HOME" "$TMP/fake" "$OR_FAKE"
printf '#!/bin/sh\nexec python3 "%s/orca_fake.py" "$@"\n' "$HERE" >"$TMP/fake/orca"
printf '#!/bin/sh\necho "tmux $*" >> "%s/otros.log"\nexit 4\n' "$TMP" >"$TMP/fake/tmux"
cat >"$TMP/fake/gh" <<EOS
#!/bin/sh
echo "gh \$*" >> "$TMP/otros.log"
[ "\$1 \$2" = "pr view" ] && { echo claude/7-algo; exit 0; }
exit 4
EOS
chmod +x "$TMP/fake"/*; : >"$TMP/otros.log"; : >"$TMP/confirm.log"
# la copia de bk: sus lib/ enlazadas, salvo la confirmación humana
HWS="$TMP/bk"; mkdir -p "$HWS/bin" "$HWS/lib"
for f in "$ROOT"/lib/*; do
  case "${f##*/}" in human_cli.py|human_confirm.py|__pycache__) ;; *) ln -s "$f" "$HWS/lib/${f##*/}" ;; esac
done
for d in "$ROOT"/*; do case "${d##*/}" in bin|lib|tests) ;; *) ln -s "$d" "$HWS/${d##*/}" ;; esac; done
cp "$ROOT/bin/bk" "$HWS/bin/bk"
printf 'raise SystemExit(0)\n' >"$HWS/lib/human_cli.py"
cat >"$HWS/lib/human_confirm.py" <<'PY'
import os
import sys
with open(os.environ["BK_CONFIRM_LOG"], "a", encoding="utf-8") as log:
    log.write(" ".join(sys.argv[1:]) + "\n")
PY
cnt() { awk -v p="$1" 'index($0, p) == 1 {c++} END {print c + 0}' "$OR_FAKE/log"; }
first() { awk -v p="$1" 'index($0, p) == 1 {print; exit}' "$OR_FAKE/log"; }
BK="$HWS/bin/bk"
export PATH="$TMP/fake:$PATH"
REG="$HOME/.cache/bk/orca/terminals.json"; STATE="$HOME/.cache/sketchybar/agents"
mkdir -p "${REG%/*}" "$STATE"; echo '{}' >"$REG"; : >"$OR_FAKE/log"
out=""

REPO="$TMP/proj"; WT="$TMP/proj-wt/7"
tap_run out 0 git init -q -b main "$REPO"
tap_run out 0 git init -q --bare "$TMP/origin.git"
tap_run out 0 git -C "$REPO" remote add origin "$TMP/origin.git"
mkdir -p "$REPO/scripts/agents" "$REPO/.claude/skills/implement-issue"; : >"$REPO/scripts/agents/guardrails.py"
cat >"$REPO/.claude/skills/implement-issue/prepare.sh" <<EOF
#!/bin/sh
[ -d "$WT" ] || git -C "$REPO" worktree add -q -b claude/7-algo "$WT"; echo "Worktree: $WT"
EOF
printf '#!/bin/sh\necho released\n' >"$REPO/scripts/agents/worktree-lock.sh"
chmod +x "$REPO/.claude/skills/implement-issue/prepare.sh" "$REPO/scripts/agents/worktree-lock.sh"
tap_run out 0 git -C "$REPO" add -A
tap_run out 0 git -C "$REPO" -c user.email=t@t -c user.name=t commit -q -m init
cd "$REPO"

# hook.sh <handle> <evento>: el hook de estado, como lo corre Claude Code
cat >"$TMP/hook.sh" <<EOS
#!/bin/bash
printf '{"session_id":"sess-%s","hook_event_name":"%s","cwd":"%s"}' "\$1" "\$2" "$WT" \\
  | ORCA_TERMINAL_HANDLE="\$1" PATH="$TMP/fake:\$PATH" "$ROOT/hooks/agent_state.sh"
EOS
chmod +x "$TMP/hook.sh"

# un agente de verdad (bk run 7 → term_1, ventana i7, con su tarea)
tap_run out 0 "$BK" run 7 --role implementer
H=$(jq -r 'keys[0] // empty' "$REG")
[ "$H" = term_1 ]; tap_check $? "preparación: bk run 7 abre el agente i7 en term_1" "$H | $out"
TD=$(python3 "$ROOT/lib/tasks.py" find --window i7 2>/dev/null || true)
printf 'línea uno\nlínea dos\n' >"$OR_FAKE/screen-term_1"
: >"$TD/queue.jsonl"   # la cola vacía: leerla no falla aunque say no encole nada

# --- bk say ---
: >"$OR_FAKE/log"
tap_run out 0 "$TMP/hook.sh" term_1 Stop
tap_run out 0 "$BK" say i7 "hola agente"
s=$(first "terminal send")
[ "$s" = "terminal send --terminal term_1 --text hola agente --enter --json" ]; tap_check $? "say: le escribe al agente de Orca con terminal send" "$s | $out"
t=$(grep -c '^tmux' "$TMP/otros.log" || true)
[ "$t" = 0 ]; tap_check $? "say: con Orca no llama a tmux" "$(cat "$TMP/otros.log")"
c=$(cat "$TMP/confirm.log")
[ "$c" = "bk say i7" ]; tap_check $? "say: la persona confirma el agente antes de escribirle" "got '$c'"

# trabajando: encolado, no escribe
: >"$OR_FAKE/log"
tap_run out 0 "$TMP/hook.sh" term_1 UserPromptSubmit
tap_run out 0 "$BK" say i7 "para después"
[ "$(cnt 'terminal send')" = 0 ]; tap_check $? "say: con el agente trabajando no escribe en su terminal" "$(cat "$OR_FAKE/log")"
q=$(jq -r '.msg' "$TD/queue.jsonl" 2>/dev/null)
[ "$q" = "para después" ]; tap_check $? "say: con el agente trabajando lo encola en su tarea" "got '$q' en $TD"
[[ "$out" == *encolado* ]]; tap_check $? "say: avisa que quedó encolado" "$out"
# al terminar el turno el hook lo escribe: bk _drain
tap_run out 0 "$BK" _drain "$TD" term_1
s=$(first "terminal send")
[ "$s" = "terminal send --terminal term_1 --text para después --enter --json" ]; tap_check $? "drain: al terminar el turno escribe lo encolado en la terminal" "$s"
# --now
: >"$OR_FAKE/log"
tap_run out 0 "$BK" say --now i7 "ya mismo"
[ "$(cnt 'terminal send --terminal term_1 --text ya mismo')" = 1 ]; tap_check $? "say --now: escribe aunque esté trabajando" "$(cat "$OR_FAKE/log")"

# menú abierto: pasa un número
tap_run out 0 "$TMP/hook.sh" term_1 Stop
printf 'Do you want to proceed?\n ❯ 1. Yes\n   2. No\n Esc to cancel\n' >"$OR_FAKE/screen-term_1"
: >"$OR_FAKE/log"
tap_run out 0 "$BK" say i7 2
[ "$(cnt 'terminal send --terminal term_1 --text 2 ')" = 1 ]; tap_check $? "say: con un menú abierto escribe el número" "$(cat "$OR_FAKE/log")"
printf 'línea uno\nlínea dos\n' >"$OR_FAKE/screen-term_1"

# --- bk peek ---
tap_run out 0 "$BK" peek i7
[[ "$out" == *"línea dos"* ]]; tap_check $? "peek: muestra la pantalla del agente de Orca" "$out"
tap_run out 0 "$BK" peek
[[ "$out" == *i7* && "$out" == *"línea uno"* ]]; tap_check $? "peek sin agente: resume la pantalla de cada agente de Orca" "$out"

# una fila cortada al ancho de la terminal se une con la anterior (como tmux con -J): el pie de un menú partido en dos filas
printf 'Do you want to proceed?\n ❯ 1. Yes\n   2. No\n Esc to \n~~cancel\n' >"$OR_FAKE/screen-term_1"
tap_run out 0 "$BK" peek i7
[[ "$out" == *"Esc to cancel"* ]]; tap_check $? "peek: une las filas cortadas al ancho de la terminal" "$out"
printf 'línea uno\nlínea dos\n' >"$OR_FAKE/screen-term_1"

# --- bk watch ---
: >"$OR_FAKE/log"
tap_run out 0 "$BK" watch i7
f=$(first "terminal focus")
[ "$f" = "terminal focus --terminal term_1 --json" ]; tap_check $? "watch: con Orca muestra la terminal del agente" "$f | $out"
t=$(grep -c '^tmux' "$TMP/otros.log" || true)
[ "$t" = 0 ]; tap_check $? "watch: con Orca no llama a tmux" "$(cat "$TMP/otros.log")"

# --- bk review y bk fix ---
: >"$OR_FAKE/log"
tap_run out 0 "$BK" review 12
c=$(first "terminal create")
[[ "$c" == *"--title pr12 "* && "$c" == *"/review-pr 12"* ]]; tap_check $? "review: abre una terminal pr12 que corre /review-pr 12" "$c | $out"
r=$(jq -r '.[] | select(.win == "pr12") | "\(.kind) \(.role) \(.ref)"' "$REG")
[ "$r" = "agent reviewer #12" ]; tap_check $? "review: la anota en el registro como reviewer del PR" "got '$r'"
: >"$OR_FAKE/log"
tap_run out 0 "$BK" say pr12 "mirá el diff"
[ "$(cnt 'terminal send --terminal term_2 --text mirá el diff')" = 1 ]; tap_check $? "say: llega también al reviewer" "$(cat "$OR_FAKE/log")"
: >"$OR_FAKE/log"
tap_run out 0 "$BK" fix 12 "corregí el test"
c=$(first "terminal create")
[[ "$c" == *"--title f12 "* && "$c" == *"Retomás el PR #12"* && "$c" == *"corregí el test"* ]]; tap_check $? "fix: abre una terminal f12 con la instrucción para el PR" "$c | $out"
[[ "$c" == *"--worktree path:$WT "* ]]; tap_check $? "fix: la terminal va en el worktree de la rama del PR" "$c"
r=$(jq -r '.[] | select(.win == "f12") | "\(.kind) \(.role)"' "$REG")
[ "$r" = "agent implementer" ]; tap_check $? "fix: la anota en el registro como implementer" "got '$r'"
n=$(grep -c '^tmux' "$TMP/otros.log" || true)
[ "$n" = 0 ]; tap_check $? "review y fix: con Orca no llaman a tmux" "$(cat "$TMP/otros.log")"

# --- lo que no tiene que pasar (estado 1: agregado después del rojo) ---
tap_run out 0 "$TMP/hook.sh" term_1 Stop
printf 'Do you want to proceed?\n ❯ 1. Yes\n   2. No\n Esc to cancel\n' >"$OR_FAKE/screen-term_1"
: >"$OR_FAKE/log"
tap_run out 1 "$BK" say i7 "un texto"
[ "$(cnt 'terminal send')" = 0 ]; tap_check $? "say: con un menú abierto no escribe un texto" "$(cat "$OR_FAKE/log")"
[[ "$out" == *"menú abierto"* ]]; tap_check $? "say: con un menú abierto avisa y pide el número" "$out"
printf 'línea uno\nlínea dos\n' >"$OR_FAKE/screen-term_1"
# el mismo pie partido en dos filas: bk say lo reconoce como menú y no manda el texto (su Enter elegiría la opción marcada)
printf 'Do you want to proceed?\n ❯ 1. Yes\n   2. No\n Esc to \n~~cancel\n' >"$OR_FAKE/screen-term_1"
: >"$OR_FAKE/log"
tap_run out 1 "$BK" say i7 "otra cosa"
[ "$(cnt 'terminal send')" = 0 ]; tap_check $? "say: un pie de menú partido en dos filas se reconoce y no escribe el texto" "$(cat "$OR_FAKE/log")"
printf 'línea uno\nlínea dos\n' >"$OR_FAKE/screen-term_1"
tap_run out 1 "$BK" say i99 "hola"
[ "$(cnt 'terminal send')" = 0 ]; tap_check $? "say: un agente que no existe no escribe en ninguna terminal" "$(cat "$OR_FAKE/log")"
tap_run out 1 "$BK" watch
[[ "$out" == *"bk go"* ]]; tap_check $? "watch sin agente: con Orca dice que es de tmux y manda a bk go" "$out"
tap_run out 1 "$BK" watch --all
[[ "$out" == *"bk go"* ]]; tap_check $? "watch --all: con Orca dice que es de tmux y manda a bk go" "$out"
t=$(grep -c '^tmux' "$TMP/otros.log" || true)
[ "$t" = 0 ]; tap_check $? "say, peek y watch: con Orca no llaman a tmux ni cuando fallan" "$(cat "$TMP/otros.log")"

# --- pantalla que no se pudo leer (revisión del PR #166): sin leerla no se escribe, el Enter podría elegir una opción ---
tap_run out 0 "$TMP/hook.sh" term_1 Stop
: >"$OR_FAKE/log"; : >"$OR_FAKE/read-falla"
tap_run out 1 "$BK" say i7 "sin leer"
[ "$(cnt 'terminal send')" = 0 ]; tap_check $? "say: si Orca no deja leer la pantalla no escribe" "$(cat "$OR_FAKE/log")"
[[ "$out" == *"no pude leer la pantalla"* ]]; tap_check $? "say: si no pudo leer la pantalla lo dice" "$out"
# lo encolado no se escribe ni se pierde: sigue en la cola para el próximo turno
tap_run out 0 "$TMP/hook.sh" term_1 UserPromptSubmit
tap_run out 0 "$BK" say i7 "guardado"
: >"$OR_FAKE/log"
tap_run out 0 "$BK" _drain "$TD" term_1
[ "$(cnt 'terminal send')" = 0 ]; tap_check $? "drain: si no pudo leer la pantalla no escribe lo encolado" "$(cat "$OR_FAKE/log")"
q=""; [ ! -f "$TD/queue.jsonl" ] || q=$(jq -r '.msg' "$TD/queue.jsonl")
[ "$q" = "guardado" ]; tap_check $? "drain: si no pudo leer la pantalla el mensaje sigue en la cola" "got '$q'"
rm -f "$OR_FAKE/read-falla"
tap_run out 0 "$BK" _drain "$TD" term_1
[ "$(cnt 'terminal send --terminal term_1 --text guardado')" = 1 ]; tap_check $? "drain: con la pantalla legible escribe lo que quedó en la cola" "$(cat "$OR_FAKE/log")"
tap_run out 0 "$TMP/hook.sh" term_1 Stop
# tail y tailRows con distinto largo: las filas no se pueden unir, un pie de menú partido no se reconocería
printf 'Do you want to proceed?\n ❯ 1. Yes\n   2. No\n Esc to \n~~cancel\n' >"$OR_FAKE/screen-term_1"
echo '[{"wrapped": false, "trailingSpaces": 0}]' >"$OR_FAKE/rawrows-term_1"
: >"$OR_FAKE/log"
tap_run out 1 "$BK" say i7 "con filas de menos"
[ "$(cnt 'terminal send')" = 0 ]; tap_check $? "say: con tail y tailRows de distinto largo no escribe" "$(cat "$OR_FAKE/log")"
# lo mismo si la pantalla no es una lista de filas
rm -f "$OR_FAKE/rawrows-term_1"; echo 'null' >"$OR_FAKE/rawtail-term_1"
tap_run out 1 "$BK" say i7 "con una pantalla rara"
[ "$(cnt 'terminal send')" = 0 ]; tap_check $? "say: si la pantalla no es una lista de filas no escribe" "$(cat "$OR_FAKE/log")"
rm -f "$OR_FAKE/rawtail-term_1"
printf 'línea uno\nlínea dos\n' >"$OR_FAKE/screen-term_1"
# una fila cortada vacía no agrega los espacios de la anterior
printf 'abc   \n~~\n' >"$OR_FAKE/screen-term_1"
tap_run out 0 "$BK" peek i7
[ "$out" = abc ]; tap_check $? "peek: una fila cortada vacía no agrega los espacios de la anterior" "got '$out'"
printf 'línea uno\nlínea dos\n' >"$OR_FAKE/screen-term_1"

# --- sin agentes ---
echo '{}' >"$REG"
tap_run out 0 "$BK" peek
[[ "$out" == *"sin agentes en Orca"* ]]; tap_check $? "peek sin agentes: con Orca lo dice" "got '$out'"
: >"$OR_FAKE/log"
tap_run out 1 "$BK" say "hola"
[[ "$out" == *"sin agentes en Orca"* ]]; tap_check $? "say sin agentes: con Orca lo dice" "got '$out'"

tap_done
