#!/usr/bin/env bash
# shellcheck disable=SC2319  # "<condición>; tap_check $?" es el patrón de los tests (tap.sh)
# bk --dry-run chat / ws: dice qué abriría y no abre nada. El 2026-11-05, `bk --dry-run chat` abrió cuatro
# workspaces reales desde un test. Acá bk ve un Orca falso que anota lo que le piden.
set -u
HERE="$(cd "$(dirname "$0")" && pwd)"; ROOT="$(dirname "$HERE")"
# shellcheck disable=SC1091  # tap.sh se carga en tiempo de ejecución
. "$ROOT/scripts/agents/tap.sh"
tap_begin "tests/test_chat_dry_run.sh"
TMP=$(cd "$(mktemp -d)" && pwd -P)
# shellcheck disable=SC2016  # se expande al salir, no ahora
tap_at_exit 'rm -rf "$TMP"'
unset BK_ACCOUNT BK_ACCOUNT_CLAUDE BK_PROJECT BK_WS_NAME BK_CHAT_PROVIDER
export HOME="$TMP/home" XDG_STATE_HOME="$TMP/state" PYTHONPYCACHEPREFIX="$TMP/pycache"; mkdir -p "$HOME"
# shellcheck source=/dev/null
. "$HERE/orca_fake.sh"; orca_fake "$TMP/fake"
export PATH="$TMP/fake:$PATH"
REPO="$TMP/proj"; out=""; txt=""
tap_run out 0 git init -q -b main "$REPO"
tap_run out 0 git -C "$REPO" -c user.email=t@t -c user.name=t commit -q --allow-empty -m init
cd "$REPO" || exit 1
# dry <args>: la salida de bk sin colores, en $txt
dry() { : >"$OR_FAKE/log"; tap_run out 0 "$ROOT/bin/bk" --dry-run "$@"; txt=$(sed $'s/\x1b\\[[0-9;]*m//g' <<<"$out"); }
changes() { awk '/^(terminal (create|close|send|focus|rename)|worktree (set|activate))/ {n++} END {print n + 0}' "$OR_FAKE/log"; }   # lo que le cambiaría algo a Orca

dry chat
[ "$txt" = "(dry-run: abriría otro chat en el workspace de proj en Orca)" ]; tap_check $? "bk chat: dice qué abriría" "$txt"
[ "$(changes)" = 0 ]; tap_check $? "bk chat: no abre nada en Orca" "$(cat "$OR_FAKE/log")"
dry chat --rama 'Prueba ñ'
[ "$txt" = "(dry-run: crearía la rama chat/prueba-n en $TMP/proj-wt/chat-prueba-n)
(dry-run: abriría el chat proj-prueba-n en Orca, en $TMP/proj-wt/chat-prueba-n)" ]; tap_check $? "bk chat --rama: dice qué rama y qué chat" "$txt"
[ "$(changes)" = 0 ]; tap_check $? "bk chat --rama: no abre nada en Orca" "$(cat "$OR_FAKE/log")"
[ ! -e "$TMP/proj-wt" ]; tap_check $? "bk chat --rama: no crea el worktree"
ramas=$(git -C "$REPO" branch --list 'chat/*')
[ -z "$ramas" ]; tap_check $? "bk chat --rama: no crea la rama" "$ramas"
dry chat --suelto
[ "$txt" = "(dry-run: abriría un chat sin proyecto en $HOME/.bk/chats)" ]; tap_check $? "bk chat --suelto: dice dónde" "$txt"
[ "$(changes)" = 0 ]; tap_check $? "bk chat --suelto: no abre nada en Orca" "$(cat "$OR_FAKE/log")"
[ ! -d "$HOME/.bk/chats" ]; tap_check $? "bk chat --suelto: no crea la carpeta"
dry ws "$REPO"
[ "$txt" = "(dry-run: mostraría $REPO en Orca)" ]; tap_check $? "bk ws: dice qué workspace" "$txt"
[ "$(changes)" = 0 ]; tap_check $? "bk ws: no muestra nada en Orca" "$(cat "$OR_FAKE/log")"
dry
[ "$txt" = "(dry-run: mostraría $REPO en Orca)" ]; tap_check $? "bk sin comando: el workspace del proyecto de esta carpeta" "$txt"
tap_run out 0 "$ROOT/bin/bk"
[[ "$(cat "$OR_FAKE/log")" == *"worktree activate --worktree path:$REPO --json"* ]]; tap_check $? "bk sin comando ni --dry-run muestra ese workspace en Orca" "$(cat "$OR_FAKE/log")"

tap_done
