#!/usr/bin/env bash
# shellcheck disable=SC2319,SC2164,SC2016  # tap_at_exit expande al salir; "<condición>; tap_check $?" es el patrón de los tests (tap.sh); si cd falla, la trampa ERR de tap.sh corta la corrida
# Los chats de bk en Orca (#152): bk chat (--nombre, --suelto, --desde), bk name y bk handoff con terminales de Orca.
# Aislado como tests/test_orca.sh: HOME y estado en una carpeta temporal, el `orca` falso (tests/orca_fake.py) y tmux y gh
# que fallan y anotan. No abre Orca ni tmux.
set -u
HERE="$(cd "$(dirname "$0")" && pwd)"; ROOT="$(dirname "$HERE")"
# shellcheck disable=SC1091  # tap.sh se carga en tiempo de ejecución
. "$ROOT/scripts/agents/tap.sh"
tap_begin "tests/test_orca_chat.sh"
TMP=$(cd "$(mktemp -d /tmp/bkoc.XXXXXX)" && pwd -P)
tap_at_exit 'rm -rf "$TMP" 2>/dev/null || { sleep 2; rm -rf "$TMP"; }'
unset TMUX TMUX_PANE HC_TERMINAL_ID ORCA_TERMINAL_HANDLE BK_ACCOUNT BK_ACCOUNT_CLAUDE BK_TASK_DIR BK_PROJECT BK_TMP_ROOT TMPDIR GH_CONFIG_DIR BK_WS_NAME BK_CHAT_PROVIDER
export BK_BACKEND=orca HOME="$TMP/h" XDG_STATE_HOME="$TMP/state" BK_FORCE=1 BK_BOT=0 BK_NO_WARM=1 OR_FAKE="$TMP/orca" \
       BK_HANDOFF_DIR="$TMP/handoffs" BK_CHAT_PROVIDER=cc PYTHONPYCACHEPREFIX="$TMP/pycache"
STATE="$HOME/.cache/sketchybar/agents"   # el estado de los agentes que lee bk (en este HOME, no en el real)
mkdir -p "$HOME" "$TMP/fake" "$OR_FAKE" "$BK_HANDOFF_DIR" "$STATE"
printf '#!/bin/sh\nexec python3 "%s/orca_fake.py" "$@"\n' "$HERE" >"$TMP/fake/orca"
for b in tmux gh; do printf '#!/bin/sh\necho "%s $*" >> "%s/otros.log"\nexit 4\n' "$b" "$TMP" >"$TMP/fake/$b"; done
chmod +x "$TMP/fake"/*; : >"$TMP/otros.log"
# shellcheck disable=SC2329  # log se usa en las descripciones, dentro de $(…)
log() { cat "$OR_FAKE/log"; }
cnt() { awk -v p="$1" 'index($0, p) == 1 {c++} END {print c + 0}' "$OR_FAKE/log"; }
first() { awk -v p="$1" 'index($0, p) == 1 {print; exit}' "$OR_FAKE/log"; }
last() { awk -v p="$1" 'index($0, p) == 1 {l = $0} END {print l}' "$OR_FAKE/log"; }
REG="$HOME/.cache/bk/orca/terminals.json"
mkdir -p "${REG%/*}"; echo '{}' >"$REG"; : >"$OR_FAKE/log"
out=""

REPO="$TMP/proj"
tap_run out 0 git init -q -b main "$REPO"
tap_run out 0 git -C "$REPO" -c user.email=t@t -c user.name=t commit -q --allow-empty -m init
cd "$REPO"

# --- bk chat ---
tap_run out 0 env PATH="$TMP/fake:$PATH" "$ROOT/bin/bk" --dry-run chat
n=$(cnt "terminal create")
[ "$n" = 0 ]; tap_check $? "chat --dry-run: no le pide nada a Orca" "$n creates | $out"

tap_run out 0 env PATH="$TMP/fake:$PATH" "$ROOT/bin/bk" chat
create=$(first "terminal create")
[[ "$create" == "terminal create --worktree path:$REPO --title proj --command "* ]]; tap_check $? "chat: abre la terminal en el workspace principal del proyecto, con el nombre del proyecto" "$create | $out"
[[ "$create" == *"BK_BACKEND=orca"* && "$create" == *"BK_PROJECT=$REPO"* ]]; tap_check $? "chat: la terminal arranca con el backend y el proyecto" "$create"
[[ "$create" == *"claude"* ]]; tap_check $? "chat: corre claude, el proveedor elegido" "$create"
H=$(jq -r 'to_entries[] | select(.value.win == "proj") | .key' "$REG")
[ "$H" = term_1 ]; tap_check $? "chat: anota la terminal en el registro de bk" "$(cat "$REG")"
row=$(jq -r --arg h "$H" '.[$h] | "\(.kind) \(.project) \(.provider)"' "$REG")
[ "$row" = "chat proj cc" ]; tap_check $? "chat: el registro dice tipo chat, proyecto y proveedor" "$row"
n=$(awk 'END {print NR}' "$TMP/otros.log")
[ "$n" = 0 ]; tap_check $? "chat: no llama a tmux ni a gh" "$(cat "$TMP/otros.log")"

tap_run out 0 env PATH="$TMP/fake:$PATH" "$ROOT/bin/bk" chat
create=$(last "terminal create")
[[ "$create" == "terminal create --worktree path:$REPO --title proj-2 "* ]]; tap_check $? "chat: el segundo chat del proyecto es proj-2" "$create | $out"

tap_run out 0 env PATH="$TMP/fake:$PATH" "$ROOT/bin/bk" chat --nombre mejoras
create=$(last "terminal create")
[[ "$create" == "terminal create --worktree path:$REPO --title mejoras "* ]]; tap_check $? "chat --nombre: la pestaña lleva ese nombre" "$create | $out"
nm=$(jq -r 'to_entries[] | select(.value.name == "mejoras") | .value.win' "$REG")
[ "$nm" = proj-3 ]; tap_check $? "chat --nombre: el registro guarda el nombre y la ventana sigue siendo proj-3" "$nm | $(cat "$REG")"

tap_run out 0 env PATH="$TMP/fake:$PATH" "$ROOT/bin/bk" chat --suelto
create=$(last "terminal create")
[[ "$create" == "terminal create --worktree path:$REPO --title suelto --command cd '$HOME/.bk/chats' && "* ]]; tap_check $? "chat --suelto: en el workspace del proyecto de acá, con cd a la carpeta de chats sueltos" "$create | $out"
k=$(jq -r 'to_entries[] | select(.value.win == "suelto") | .value.kind' "$REG")
[ "$k" = chat ]; tap_check $? "chat --suelto: queda en el registro como chat" "$(cat "$REG")"

# --- bk name ---
tap_run out 0 env PATH="$TMP/fake:$PATH" ORCA_TERMINAL_HANDLE=term_1 "$ROOT/bin/bk" name "arreglar el login"
r=$(last "terminal rename")
[ "$r" = "terminal rename --terminal term_1 --title arreglar el login --json" ]; tap_check $? "name: renombra la terminal con orca terminal rename" "$r | $out"
nm=$(jq -r '.term_1.name' "$REG")
[ "$nm" = "arreglar el login" ]; tap_check $? "name: el registro guarda el nombre" "$nm"
tap_run out 0 env PATH="$TMP/fake:$PATH" ORCA_TERMINAL_HANDLE=term_1 "$ROOT/bin/bk" name
[ "$out" = "arreglar el login" ]; tap_check $? "name: sin nombre, lo muestra" "$out"
tap_run out 0 env PATH="$TMP/fake:$PATH" ORCA_TERMINAL_HANDLE=term_1 "$ROOT/bin/bk" name -
r=$(last "terminal rename")
[ "$r" = "terminal rename --terminal term_1 --json" ]; tap_check $? "name -: devuelve el título automático de la pestaña" "$r | $out"
nm=$(jq -r '.term_1.name // ""' "$REG")
[ -z "$nm" ]; tap_check $? "name -: borra el nombre del registro" "$nm"

# (sin rojo propio: esperan que bk salga con 1)
tap_run out 1 env PATH="$TMP/fake:$PATH" "$ROOT/bin/bk" name algo
[[ "$out" == *"bk name va desde un chat de bk en Orca"* ]]; tap_check $? "name: fuera de un chat de Orca falla y lo dice" "$out"
tap_run out 1 env PATH="$TMP/fake:$PATH" ORCA_TERMINAL_HANDLE=term_9 "$ROOT/bin/bk" name x
[[ "$out" == *"bk name va desde un chat de bk en Orca"* ]]; tap_check $? "name: una terminal que no es un chat de bk no se renombra" "$out"

# --- bk handoff ---
# el chat proj (term_1) trabaja con la sesión s1: el hook de estado la anotó con su terminal
echo '{"pane": "term_1", "state": "waiting", "provider": "claude"}' >"$STATE/s1.json"
: >"$OR_FAKE/log"
tap_run out 0 env PATH="$TMP/fake:$PATH" "$ROOT/bin/bk" handoff proj
send=$(first "terminal send --terminal term_1")
[[ "$send" == *"bk handoff --pedido --sid s1"* ]]; tap_check $? "handoff: le pide el resumen al chat de Orca por su nombre" "$send | $out"
tap_run out 0 env PATH="$TMP/fake:$PATH" "$ROOT/bin/bk" handoff --cerrar proj
[ -f "$BK_HANDOFF_DIR/s1.cerrar" ]; tap_check $? "handoff --cerrar: deja la marca para cerrar el chat viejo" "$(ls "$BK_HANDOFF_DIR")"
# el agente guardó el resumen: la persona lo había pedido, así que abre el chat nuevo y cierra el viejo
cat >"$BK_HANDOFF_DIR/s1.json" <<JSON
{"sid": "s1", "session": "proj", "ws": "", "name": "", "cwd": "$REPO", "branch": "main", "account": "default", "provider": "claude", "via": "persona", "ts": 1}
JSON
printf '# Seguir desde s1: el login\n## Falta (en orden)\n1. Primer paso: probar\n' >"$BK_HANDOFF_DIR/s1.md"
: >"$OR_FAKE/log"
tap_run out 0 env PATH="$TMP/fake:$PATH" "$ROOT/bin/bk" handoff --listo s1
create=$(first "terminal create")
[[ "$create" == "terminal create --worktree path:$REPO --title "* && "$create" == *"handoff.py"*take*s1* ]]; tap_check $? "handoff --listo: abre el chat nuevo en Orca con el resumen" "$create | $out"
n=$(cnt "terminal close --terminal term_1")
[ "$n" = 1 ]; tap_check $? "handoff --listo con --cerrar: cierra el chat viejo" "$(log) | $out"
[ ! -f "$BK_HANDOFF_DIR/s1.cerrar" ]; tap_check $? "handoff --listo: la marca de cerrar se usa una sola vez" "$(ls "$BK_HANDOFF_DIR")"

# bk chat --desde: un chat nuevo en la carpeta del resumen, con la cuenta del resumen
printf '# Seguir desde s2: algo\n' >"$BK_HANDOFF_DIR/s2.md"
cat >"$BK_HANDOFF_DIR/s2.json" <<JSON
{"sid": "s2", "session": "proj-2", "ws": "", "name": "", "cwd": "$REPO", "branch": "main", "account": "default", "provider": "claude", "ts": 1}
JSON
tap_run out 0 env PATH="$TMP/fake:$PATH" "$ROOT/bin/bk" --dry-run chat --desde s2
[[ "$out" == proj*"$REPO"*"take"*"s2"* ]]; tap_check $? "chat --desde --dry-run: dice el chat nuevo, la carpeta y el comando con el resumen" "$out"
tap_run out 0 env PATH="$TMP/fake:$PATH" "$ROOT/bin/bk" chat --desde s2
create=$(last "terminal create")
[[ "$create" == *take*s2* ]]; tap_check $? "chat --desde: el chat nuevo toma el resumen" "$create | $out"

# Orca no responde: no se abre otro chat (podría quedar duplicado)
: >"$OR_FAKE/log"; echo siempre >"$OR_FAKE/list-falla"
tap_run out 1 env PATH="$TMP/fake:$PATH" "$ROOT/bin/bk" chat
n=$(cnt "terminal create")
[ "$n" = 0 ]; tap_check $? "chat: si Orca no responde no abre otra terminal" "$(log) | $out"
rm -f "$OR_FAKE/list-falla"

# handoff.py conoce de dónde viene un chat de Orca: ventana, nombre, cuenta y carpeta salen del registro de bk
out=$(python3 "$ROOT/lib/handoff.py" pedido --sid s7 --pane term_2 --cwd "$REPO" | grep -o 'sesión s7 · [^·]*' | head -1) || out=""
[[ "$out" == *"sesión s7 · proj-2"* || "$out" == *"sesión s7 · mejoras"* ]]; tap_check $? "handoff.py: el pedido de un chat de Orca dice su ventana (del registro)" "$out"

# sin --pane, el pedido toma la terminal de ORCA_TERMINAL_HANDLE
out=$(ORCA_TERMINAL_HANDLE=term_2 python3 "$ROOT/lib/handoff.py" pedido --sid s8 --cwd "$REPO" | grep -o 'sesión s8 · [^·]*' | head -1) || out=""
[[ "$out" == *"sesión s8 · proj-2"* || "$out" == *"sesión s8 · mejoras"* ]]; tap_check $? "handoff.py: sin --pane usa la terminal de ORCA_TERMINAL_HANDLE" "$out"
# el hook de Codex anota la terminal de Orca como pane
echo '{"hook_event_name": "SessionStart", "session_id": "cx1", "cwd": "/x"}' >"$TMP/ev.json"
tap_run out 0 env ORCA_TERMINAL_HANDLE=term_77 BK_AGENT_STATE_DIR="$STATE" python3 "$ROOT/hooks/codex_handoff.py" <"$TMP/ev.json"
pane=$(jq -r '.pane // ""' "$STATE/cx1.json" 2>/dev/null) || pane=""
[ "$pane" = term_77 ]; tap_check $? "hook de Codex: anota la terminal de Orca como pane" "$pane | $out"

# --- la revisión del PR (#161) ---
# (sin rojo propio: los de abajo esperan que bk salga con 1, o con el código viejo salen con 1 y el rojo no los admite)
# 1. --desde: si falla el registro, la terminal nueva (que ya tomó el resumen) no se cierra
printf '# Seguir desde s3: algo\n' >"$BK_HANDOFF_DIR/s3.md"
cat >"$BK_HANDOFF_DIR/s3.json" <<JSON
{"sid": "s3", "session": "proj-2", "ws": "", "name": "", "cwd": "$REPO", "branch": "main", "account": "default", "provider": "claude", "ts": 1}
JSON
: >"$OR_FAKE/log"; mkdir "$REG.lock"
tap_run out 1 env PATH="$TMP/fake:$PATH" "$ROOT/bin/bk" chat --desde s3
rmdir "$REG.lock"
n=$(cnt "terminal close")
[ "$n" = 0 ]; tap_check $? "chat --desde: si falla el registro no cierra la terminal que tomó el resumen" "$(log) | $out"
[[ "$out" == *"queda abierta"* ]]; tap_check $? "chat --desde: si falla el registro avisa que la terminal queda abierta" "$out"

# 2. el handoff de un chat suelto: la carpeta de chats sueltos no es de Orca, el chat nuevo va al workspace del viejo
mkdir -p "$TMP/fuera"; printf '%s\n' "$HOME/.bk/chats" "$TMP/fuera" >"$OR_FAKE/reject"
tap_run out 0 env PATH="$TMP/fake:$PATH" "$ROOT/bin/bk" chat --suelto
tap_run out 0 env PATH="$TMP/fake:$PATH" "$ROOT/bin/bk" chat --suelto
cd "$TMP/fuera"   # el workspace del viejo, no la carpeta de acá, es el que vale
mkdir -p "$HOME/.bk/chats"
printf '# Seguir desde s4: suelto\n' >"$BK_HANDOFF_DIR/s4.md"
cat >"$BK_HANDOFF_DIR/s4.json" <<JSON
{"sid": "s4", "session": "suelto-2", "ws": "", "name": "", "cwd": "$HOME/.bk/chats", "branch": "", "account": "default", "provider": "claude", "ts": 1}
JSON
: >"$OR_FAKE/log"
tap_run out 0 env PATH="$TMP/fake:$PATH" "$ROOT/bin/bk" chat --desde s4
create=$(last "terminal create")
[[ "$create" == "terminal create --worktree path:$REPO "* ]]; tap_check $? "chat --desde de un chat suelto: abre el chat nuevo en el workspace del viejo" "$create | $out"
cd "$REPO"

# 3. bk chat --suelto desde una carpeta que no es de Orca, y bk chat desde un chat suelto
echo "[{\"path\": \"$REPO\", \"displayName\": \"proj\"}]" >"$OR_FAKE/worktrees.json"
cd "$TMP/fuera"
: >"$OR_FAKE/log"
tap_run out 0 env PATH="$TMP/fake:$PATH" "$ROOT/bin/bk" chat --suelto
create=$(last "terminal create")
[[ "$create" == "terminal create --worktree path:$REPO "* ]]; tap_check $? "chat --suelto: fuera de un proyecto de Orca usa un workspace que Orca conoce" "$create | $out"
: >"$OR_FAKE/log"
tap_run out 0 env PATH="$TMP/fake:$PATH" BK_PROJECT="$HOME/.bk/chats" "$ROOT/bin/bk" chat
create=$(last "terminal create")
[[ "$create" == *"--title suelto"* && "$create" == "terminal create --worktree path:$REPO "* ]]; tap_check $? "chat: desde un chat suelto abre otro suelto" "$create | $out"
cd "$REPO"

# 4. --carpeta y --rama buscan el chat por su carpeta: el mismo worktree no abre un segundo chat
tap_run out 0 env PATH="$TMP/fake:$PATH" "$ROOT/bin/bk" chat --rama login
WTL="$TMP/proj-wt/chat-login"
n0=$(cnt "terminal create")
tap_run out 0 env PATH="$TMP/fake:$PATH" "$ROOT/bin/bk" chat --carpeta "$WTL"
n1=$(cnt "terminal create")
[ "$n0" = "$n1" ]; tap_check $? "chat --carpeta: el worktree de un chat --rama ya tiene chat, lo muestra" "$n0 -> $n1 | $out"
tap_run out 0 env PATH="$TMP/fake:$PATH" "$ROOT/bin/bk" chat --rama login
n2=$(cnt "terminal create")
[ "$n1" = "$n2" ]; tap_check $? "chat --rama: repetida muestra el chat que ya está" "$n1 -> $n2 | $out"

# 4b. dos carpetas con el mismo nombre no repiten el nombre del chat
mkdir -p "$TMP/a/x" "$TMP/b/x"
tap_run out 0 env PATH="$TMP/fake:$PATH" "$ROOT/bin/bk" chat --carpeta "$TMP/a/x"
tap_run out 0 env PATH="$TMP/fake:$PATH" "$ROOT/bin/bk" chat --carpeta "$TMP/b/x"
dup=$(jq -r '[.[] | select(.kind == "chat") | .win] | group_by(.) | map(select(length > 1)) | length' "$REG")
[ "$dup" = 0 ]; tap_check $? "chat --carpeta: dos carpetas con el mismo nombre no repiten el nombre del chat" "$dup | $(jq -c '[.[].win]' "$REG")"

# 5. Orca falla una vez al buscar el nombre libre: no se registran dos chats con el mismo nombre
: >"$OR_FAKE/log"; echo una-vez >"$OR_FAKE/list-falla"
tap_run out 1 env PATH="$TMP/fake:$PATH" "$ROOT/bin/bk" chat
n=$(cnt "terminal create")
[ "$n" = 0 ]; tap_check $? "chat: si Orca falla al buscar el nombre libre no abre otra terminal" "$(log) | $out"
rm -f "$OR_FAKE/list-falla"

# 6. bk name no manda a bk say/go: no encuentran chats en Orca
tap_run out 0 env PATH="$TMP/fake:$PATH" ORCA_TERMINAL_HANDLE=term_3 "$ROOT/bin/bk" name "otro nombre"
[[ "$out" != *"bk say"* && "$out" != *"bk go"* ]]; tap_check $? "name: no manda a bk say/go, que no ven los chats de Orca" "$out"

# 7. los chats con Codex: --rama, --carpeta y --desde
tap_run out 0 env PATH="$TMP/fake:$PATH" "$ROOT/bin/bk" chat --proveedor codex --rama cx
create=$(last "terminal create")
[[ "$create" == *"--title proj-cx "* && "$create" == *codex* ]]; tap_check $? "chat --proveedor codex --rama: abre el chat con codex" "$create | $out"
n=$(cnt "terminal create")
tap_run out 0 env PATH="$TMP/fake:$PATH" "$ROOT/bin/bk" chat --proveedor codex --carpeta "$TMP/proj-wt/chat-cx"
[ "$(cnt "terminal create")" = "$n" ]; tap_check $? "chat --proveedor codex --carpeta: el worktree de un chat --rama ya tiene chat, no abre otro" "$n | $out"
printf '# Seguir desde s5: algo\n' >"$BK_HANDOFF_DIR/s5.md"
cat >"$BK_HANDOFF_DIR/s5.json" <<JSON
{"sid": "s5", "session": "proj-2", "ws": "", "name": "", "cwd": "$REPO", "branch": "main", "account": "default", "provider": "codex", "ts": 1}
JSON
tap_run out 0 env PATH="$TMP/fake:$PATH" "$ROOT/bin/bk" chat --desde s5
create=$(last "terminal create")
[[ "$create" == *codex* && "$create" == *take*s5* ]]; tap_check $? "chat --desde con un resumen de Codex: abre codex con el resumen" "$create | $out"
pv=$(jq -r 'to_entries | map(select(.value.win == "proj-cx")) | .[0].value.provider' "$REG")
[ "$pv" = codex ]; tap_check $? "chat --proveedor codex: el registro dice codex" "$pv"

# 4. una carpeta que es su propio proyecto y Orca no conoce: se prueba una vez, no dos
printf '%s\n' "$TMP/fuera" >"$OR_FAKE/reject"
cd "$TMP/fuera"
: >"$OR_FAKE/log"
tap_run out 0 env PATH="$TMP/fake:$PATH" "$ROOT/bin/bk" chat
n=$(cnt "terminal create --worktree path:$TMP/fuera ")
[ "$n" = 1 ]; tap_check $? "chat: no reintenta dos veces la misma carpeta" "$n | $(log) | $out"
cd "$REPO"

tap_done
