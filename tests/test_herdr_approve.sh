#!/usr/bin/env bash
# bk approve confirma la tarea real antes de lanzar (#57): cancelar no lanza; aceptar confirma una vez.
set -u
HERE="$(cd "$(dirname "$0")" && pwd)"; ROOT="$(dirname "$HERE")"
# shellcheck source=/dev/null
. "$ROOT/scripts/agents/tap.sh"
tap_begin "tests/test_herdr_approve.sh"
TMP=$(cd "$(mktemp -d)" && pwd -P)
# shellcheck disable=SC2016  # se expande al salir
tap_at_exit 'rm -rf "$TMP"'
unset TMUX TMUX_PANE HC_TERMINAL_ID ORCA_TERMINAL_HANDLE BK_BACKEND BK_TASK_DIR BK_PROJECT BK_WS_NAME
export HOME="$TMP/home" XDG_STATE_HOME="$TMP/state" HD_FAKE="$TMP/herdr" BK_FORCE=1 BK_BOT=0
export BK_HC="$TMP/hc" BK_HERDR_APP="$TMP/herdr-app" BK_CONFIRM_LOG="$TMP/confirm.log"
HWS="$TMP/bk"; mkdir -p "$HOME" "$HWS/bin" "$HWS/lib" "$HD_FAKE" "$TMP/repo"
for f in "$ROOT"/lib/*; do
  case "${f##*/}" in human_cli.py|human_confirm.py) ;; *) ln -s "$f" "$HWS/lib/${f##*/}" ;; esac
done
cp "$ROOT/bin/bk" "$HWS/bin/bk"
printf '#!/bin/sh\nexec python3 "%s/herdr_fake.py" hc "$@"\n' "$HERE" >"$BK_HC"
printf '#!/bin/sh\nexec python3 "%s/herdr_fake.py" app "$@"\n' "$HERE" >"$BK_HERDR_APP"
chmod +x "$BK_HC" "$BK_HERDR_APP"
printf 'raise SystemExit(0)\n' >"$HWS/lib/human_cli.py"
# human_confirm falso: anota la operación y el destino; HC_STUB=cancel responde denegado. Nunca abre el diálogo.
cat >"$HWS/lib/human_confirm.py" <<'PY'
import os
import sys
with open(os.environ["BK_CONFIRM_LOG"], "a", encoding="utf-8") as log:
    log.write(" ".join(sys.argv[1:]) + "\n")
sys.exit(0 if os.environ.get("HC_STUB", "ok") == "ok" else 1)
PY
# una tarea de reviewer pendiente, creada con el propio lib/tasks.py en el estado temporal
python3 "$ROOT/lib/tasks.py" create proj pr9-reviewer --role reviewer --pr 9 --repo "$TMP/repo" --pending >/dev/null 2>&1
printf '{"n":1,"tabs":1,"spaces":[],"terms":{},"view":[null,null]}\n' >"$HD_FAKE/state.json"

hbk() { BK_BACKEND=herdr "$HWS/bin/bk" "$@"; }
igual() { [ "$1" = "$2" ]; }   # comparación con función: el $? de abajo es el de la comparación
: >"$BK_CONFIRM_LOG"; : >"$HD_FAKE/log"
rc=0; salida=$(trap - ERR; HC_STUB=cancel hbk approve pr9-reviewer 2>&1) || rc=$?
tap_status "$rc" 1
tap_no_traceback "$salida"
igual "$(cat "$BK_CONFIRM_LOG")" "bk approve pr9-reviewer"
tap_check $? "bk approve cancelado: confirma la tarea real, una vez"
igual "$(grep -c 'tab.new' "$HD_FAKE/log")" 0
tap_check $? "bk approve cancelado: no lanza el reviewer"

: >"$BK_CONFIRM_LOG"; : >"$HD_FAKE/log"
hbk approve pr9-reviewer >/dev/null 2>&1 || true
igual "$(wc -l <"$BK_CONFIRM_LOG" | tr -d ' ')" 1
tap_check $? "bk approve aceptado: confirma exactamente una vez"

tap_done
