#!/usr/bin/env bash
# shellcheck disable=SC2319,SC2164  # "<condición>; tap_check $?" es el patrón de los tests (tap.sh)
# bk --dry-run stop / clean --yes: dicen qué harían y no tocan nada (#137). Antes `bk stop <ventana> --dry-run`
# cerraba la ventana de verdad. Acá bk ve un tmux con socket propio (-L), nunca el tuyo, y un ps falso que solo
# muestra los procesos de esta prueba.
set -u
HERE="$(cd "$(dirname "$0")" && pwd)"; ROOT="$(dirname "$HERE")"
# shellcheck disable=SC1091  # tap.sh se carga en tiempo de ejecución
. "$ROOT/scripts/agents/tap.sh"
tap_begin "tests/test_stop_dry_run.sh"
TMP=$(mktemp -d); TMP=$(cd "$TMP" && pwd -P)
SOCK="bk-stop-dry-$$"
REAL_TMUX=$(command -v tmux)
# shellcheck disable=SC2016  # se expande al salir, no ahora
tap_at_exit '"$REAL_TMUX" -L "$SOCK" kill-server 2>/dev/null; rm -rf "$TMP"'
unset XDG_STATE_HOME BK_TASKS_DIR TMUX TMUX_PANE HC_TERMINAL_ID BK_ACCOUNT BK_ACCOUNT_CLAUDE BK_TASK_DIR BK_PROJECT BK_WS_NAME
export HOME="$TMP/home" BK_BACKEND=tmux BK_SESSION=agents BK_FORCE=1 BK_BOT=0 PYTHONPYCACHEPREFIX="$TMP/pycache"
export BK_STATE_DIR="$HOME/.cache/sketchybar/agents"
mkdir -p "$HOME" "$BK_STATE_DIR" "$TMP/fake"
REAL_PS=$(command -v ps)
printf '#!/bin/sh\nexec "%s" -L "%s" "$@"\n' "$REAL_TMUX" "$SOCK" >"$TMP/fake/tmux"
printf '#!/bin/sh\n%s "$@" | grep -F "%s/"\nexit 0\n' "$REAL_PS" "$TMP" >"$TMP/fake/ps"
chmod +x "$TMP/fake/"*
export PATH="$TMP/fake:$PATH"
tmux() { "$REAL_TMUX" -L "$SOCK" "$@"; }
bk() { bash "$ROOT/bin/bk" "$@" 2>&1 | sed 's/\x1b\[[0-9;]*m//g'; }

tmux new-session -d -s keep -n keep "sleep 300"   # mantiene vivo el servidor aunque se cierre la ventana de prueba
tmux new-session -d -s agents -n base "sleep 300"   # la ventana base mantiene viva la sesión aunque se cierre w137
tmux new-window -t agents -n w137 "sleep 300"
wins() { tmux list-windows -a -F '#{session_name}:#{window_name}'; }
PANE=$(tmux list-panes -t agents:w137 -F '#{pane_id}')
printf '{"pane": "%s"}' "$PANE" >"$BK_STATE_DIR/agente.json"

# la tarea activa del agente: stop la cancela; con --dry-run solo la nombra
tap_run TD 0 python3 "$ROOT/lib/tasks.py" create proj 137-implementer --role implementer --ref "#137" --repo "$TMP" --window w137

out=$(bk --dry-run stop w137)
wins | grep -qx agents:w137
tap_check $? "bk --dry-run stop no cierra la ventana" "$out"
[ -f "$BK_STATE_DIR/agente.json" ]
tap_check $? "bk --dry-run stop no borra el estado del agente"
case "$out" in *dry-run*w137*) rc=0 ;; *) rc=1 ;; esac
tap_check "$rc" "bk --dry-run stop dice qué ventana cerraría" "$out"
case "$out" in *cerrada*) rc=1 ;; *) rc=0 ;; esac
tap_check "$rc" "bk --dry-run stop no dice que cerró" "$out"

case "$out" in *137-implementer*) rc=0 ;; *) rc=1 ;; esac
tap_check "$rc" "bk --dry-run stop dice qué tarea cancelaría" "$out"
st=$(jq -r .status "$TD/task.json")
[ "$st" = in_progress ]
tap_check $? "bk --dry-run stop no cancela la tarea" "$st"

# clean --yes con --dry-run: solo muestra
printf '{"pane": "%%99"}' >"$BK_STATE_DIR/muerto.json"
out=$(bk --dry-run clean --yes)
[ -f "$BK_STATE_DIR/muerto.json" ]
tap_check $? "bk --dry-run clean --yes no borra el estado" "$out"
case "$out" in *listo:*) rc=1 ;; *) rc=0 ;; esac
tap_check "$rc" "bk --dry-run clean --yes no dice que limpió" "$out"

# sin --dry-run sigue cerrando (el cambio no rompe el caso normal)
tmux new-window -t agents -n w2 "sleep 300"
out=$(bk stop w2)
wins | grep -qx agents:w2
[ $? -eq 1 ]
tap_check $? "bk stop sin --dry-run cierra la ventana" "$out"

tap_done
