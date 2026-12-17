#!/usr/bin/env bash
# shellcheck disable=SC2319,SC2016  # "<condición>; tap_check $?" es el patrón de los tests (tap.sh); tap_at_exit expande al salir
# bk approve y bk say piden la confirmación de una persona antes de hacer nada (#57): cancelar no lanza ni escribe;
# aceptar confirma una sola vez. Con el Orca falso y una confirmación de mentira: nunca abre el diálogo real.
set -u
HERE="$(cd "$(dirname "$0")" && pwd)"; ROOT="$(dirname "$HERE")"
# shellcheck disable=SC1091  # se cargan en tiempo de ejecución
. "$ROOT/scripts/agents/tap.sh"
# shellcheck disable=SC1091
. "$HERE/orca_fake.sh"
tap_begin "tests/test_confirmacion.sh"
TMP=$(cd "$(mktemp -d)" && pwd -P)
tap_at_exit 'rm -rf "$TMP"'
unset BK_ACCOUNT BK_ACCOUNT_CLAUDE BK_TASK_DIR BK_PROJECT BK_TMP_ROOT
export HOME="$TMP/home" XDG_STATE_HOME="$TMP/state" BK_FORCE=1 BK_BOT=0 BK_CONFIRM_LOG="$TMP/confirm.log"
orca_fake "$TMP/fake"
printf '#!/bin/sh\nexit 4\n' >"$TMP/fake/gh"; chmod +x "$TMP/fake/gh"
export PATH="$TMP/fake:$PATH"
HWS="$TMP/bk"; mkdir -p "$HOME" "$HWS/bin" "$HWS/lib" "$TMP/repo/scripts/agents"
git init -q -b main "$TMP/repo"; : >"$TMP/repo/scripts/agents/guardrails.py"
for f in "$ROOT"/lib/*; do
  case "${f##*/}" in human_cli.py|human_confirm.py|__pycache__) ;; *) ln -s "$f" "$HWS/lib/${f##*/}" ;; esac
done
for d in "$ROOT"/*; do case "${d##*/}" in bin|lib|tests) ;; *) ln -s "$d" "$HWS/${d##*/}" ;; esac; done
cp "$ROOT/bin/bk" "$HWS/bin/bk"
printf 'raise SystemExit(0)\n' >"$HWS/lib/human_cli.py"
# anota la operación y el destino; CONFIRMA=no responde denegado
cat >"$HWS/lib/human_confirm.py" <<'PY'
import os
import sys
with open(os.environ["BK_CONFIRM_LOG"], "a", encoding="utf-8") as log:
    log.write(" ".join(sys.argv[1:]) + "\n")
sys.exit(1 if os.environ.get("CONFIRMA") == "no" else 0)
PY
BK="$HWS/bin/bk"; out=""
tap_run out 0 python3 "$ROOT/lib/tasks.py" create proj pr9-reviewer --role reviewer --pr 9 --repo "$TMP/repo" --pending

: >"$BK_CONFIRM_LOG"
tap_run out 1 env CONFIRMA=no "$BK" approve pr9-reviewer
[ "$(cat "$BK_CONFIRM_LOG")" = "bk approve pr9-reviewer" ]
tap_check $? "bk approve cancelado: pide confirmar la tarea real, una vez" "$(cat "$BK_CONFIRM_LOG")"
[ "$(orca_creates)" = 0 ]; tap_check $? "bk approve cancelado: no abre ninguna terminal" "$(cat "$OR_FAKE/log")"

: >"$BK_CONFIRM_LOG"
tap_run out 0 "$BK" approve pr9-reviewer
[ "$(cat "$BK_CONFIRM_LOG")" = "bk approve pr9-reviewer" ]
tap_check $? "bk approve aceptado: confirma exactamente una vez" "$(cat "$BK_CONFIRM_LOG")"
[ "$(orca_creates)" = 1 ]; tap_check $? "bk approve aceptado: abre el reviewer" "$out | $(cat "$OR_FAKE/log")"

: >"$BK_CONFIRM_LOG"
tap_run out 1 env CONFIRMA=no "$BK" say pr9 "dale"
[ "$(cat "$BK_CONFIRM_LOG")" = "bk say pr9" ]
tap_check $? "bk say cancelado: pide confirmar el agente, sin el texto del mensaje" "$(cat "$BK_CONFIRM_LOG")"
[ -z "$(orca_sent)" ]; tap_check $? "bk say cancelado: no escribe en la terminal" "$(orca_sent)"

tap_run out 0 "$BK" say pr9 "dale"
[ "$(orca_sent)" = "$(orca_last) dale" ]; tap_check $? "bk say aceptado: escribe una vez" "$out | $(orca_sent)"

tap_done
