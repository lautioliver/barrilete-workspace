#!/usr/bin/env bash
# Confirma con una terminal estable cuando su nombre visible supera el límite del aviso.
set -u
HERE="$(cd "$(dirname "$0")" && pwd)"; ROOT="$(dirname "$HERE")"
# shellcheck source=/dev/null
. "$ROOT/scripts/agents/tap.sh"
tap_begin "tests/test_herdr_confirm.sh"
TMP=$(cd "$(mktemp -d)" && pwd -P)
# shellcheck disable=SC2016  # se expande al salir
tap_at_exit 'rm -rf "$TMP"'
unset TMUX TMUX_PANE HC_TERMINAL_ID ORCA_TERMINAL_HANDLE BK_BACKEND BK_TASK_DIR BK_PROJECT BK_WS_NAME
export HOME="$TMP/home" XDG_STATE_HOME="$TMP/state" HD_FAKE="$TMP/herdr" BK_FORCE=1 BK_BOT=0
export BK_HC="$TMP/hc" BK_HERDR_APP="$TMP/herdr-app" BK_CONFIRM_LOG="$TMP/confirm.log"
HWS="$TMP/bk"; mkdir -p "$HOME" "$HWS/bin" "$HWS/lib" "$HD_FAKE"
for f in "$ROOT"/lib/*; do
  case "${f##*/}" in human_cli.py|human_confirm.py) ;; *) ln -s "$f" "$HWS/lib/${f##*/}" ;; esac
done
cp "$ROOT/bin/bk" "$HWS/bin/bk"
printf '#!/bin/sh\nexec python3 "%s/herdr_fake.py" hc "$@"\n' "$HERE" >"$BK_HC"
printf '#!/bin/sh\nexec python3 "%s/herdr_fake.py" app "$@"\n' "$HERE" >"$BK_HERDR_APP"
chmod +x "$BK_HC" "$BK_HERDR_APP"
printf 'raise SystemExit(0)\n' >"$HWS/lib/human_cli.py"
cat >"$HWS/lib/human_confirm.py" <<'PY'
import os
import sys
with open(os.environ["BK_CONFIRM_LOG"], "a", encoding="utf-8") as log:
    log.write(" ".join(sys.argv[1:]) + "\n")
PY
nombre_largo=$(printf 'chat-%060d' 0)
printf '{"n":1,"tabs":1,"spaces":[],"terms":{"t1":{"labels":{"bk.kind":"chat","bk.win":"%s","bk.id":"1"},"cwd":"%s","argv":["claude"]}},"view":[null,null]}\n' \
  "$nombre_largo" "$TMP" >"$HD_FAKE/state.json"

hbk() { BK_BACKEND=herdr "$HWS/bin/bk" "$@"; }
rc=0; salida=$(trap - ERR; hbk say 1 "hola al chat") || rc=$?
tap_status "$rc" 0
tap_no_traceback "$salida"
if [ "$(cat "$BK_CONFIRM_LOG")" = "bk say t1" ]; then
  tap_ok "bk say confirma el ID estable de un chat con nombre largo"
else
  tap_fail "bk say confirma el ID estable de un chat con nombre largo" "$(cat "$BK_CONFIRM_LOG")"
fi
[ "$(cat "$HD_FAKE/log")" = "hc send t1 hola al chat" ]
tap_check $? "bk say mantiene el destino original del mensaje"

tap_done
