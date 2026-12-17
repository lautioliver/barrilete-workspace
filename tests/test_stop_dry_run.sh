#!/usr/bin/env bash
# shellcheck disable=SC2319,SC2164  # "<condición>; tap_check $?" es el patrón de los tests (tap.sh)
# bk --dry-run stop / clean --yes: dicen qué harían y no tocan nada (#137). Antes `bk stop <ventana> --dry-run`
# cerraba la terminal de verdad. Acá bk ve un Orca falso, nunca el tuyo, y un ps falso que solo
# muestra los procesos de esta prueba.
set -u
HERE="$(cd "$(dirname "$0")" && pwd)"; ROOT="$(dirname "$HERE")"
# shellcheck disable=SC1091  # tap.sh se carga en tiempo de ejecución
. "$ROOT/scripts/agents/tap.sh"
tap_begin "tests/test_stop_dry_run.sh"
TMP=$(mktemp -d); TMP=$(cd "$TMP" && pwd -P)
# shellcheck disable=SC2016  # se expande al salir, no ahora
tap_at_exit 'rm -rf "$TMP"'
unset XDG_STATE_HOME BK_TASKS_DIR BK_ACCOUNT BK_ACCOUNT_CLAUDE BK_TASK_DIR BK_PROJECT BK_WS_NAME
export HOME="$TMP/home" BK_FORCE=1 BK_BOT=0 PYTHONPYCACHEPREFIX="$TMP/pycache"
export BK_STATE_DIR="$HOME/.cache/sketchybar/agents"
mkdir -p "$HOME" "$BK_STATE_DIR" "$TMP/fake"
REAL_PS=$(command -v ps)
printf '#!/bin/sh\n%s "$@" | grep -F "%s/"\nexit 0\n' "$REAL_PS" "$TMP" >"$TMP/fake/ps"
chmod +x "$TMP/fake/"*
# shellcheck source=/dev/null
. "$HERE/orca_fake.sh"; orca_fake "$TMP/fake"
export PATH="$TMP/fake:$PATH"
bk() { bash "$ROOT/bin/bk" "$@" 2>&1 | sed 's/\x1b\[[0-9;]*m//g'; }

# dos agentes de bk vivos en Orca: están en su lista de terminales y en el registro de bk
REG="$HOME/.cache/bk/orca/terminals.json"; mkdir -p "${REG%/*}"
echo '{"n": 2, "terminals": [{"handle": "term_1", "title": "w137", "worktreePath": "/a", "command": ""}, {"handle": "term_2", "title": "w2", "worktreePath": "/a", "command": ""}]}' >"$OR_FAKE/state.json"
echo '{"term_1": {"kind": "agent", "win": "w137", "project": "proj", "role": "implementer", "ref": "#137", "wt": "/a"}, "term_2": {"kind": "agent", "win": "w2", "project": "proj", "role": "implementer", "ref": "#2", "wt": "/a"}}' >"$REG"
viva() { jq -r --arg h "$1" '[.terminals[].handle] | index($h) != null' "$OR_FAKE/state.json"; }
printf '{"pane": "term_1"}' >"$BK_STATE_DIR/agente.json"

# la tarea activa del agente: stop la cancela; con --dry-run solo la nombra
tap_run TD 0 python3 "$ROOT/lib/tasks.py" create proj 137-implementer --role implementer --ref "#137" --repo "$TMP" --window w137

out=$(bk --dry-run stop w137)
[ "$(viva term_1)" = true ]
tap_check $? "bk --dry-run stop no cierra la terminal" "$out"
[ -f "$BK_STATE_DIR/agente.json" ]
tap_check $? "bk --dry-run stop no borra el estado del agente"
case "$out" in *dry-run*w137*) rc=0 ;; *) rc=1 ;; esac
tap_check "$rc" "bk --dry-run stop dice qué agente cerraría" "$out"
case "$out" in *cerrada*) rc=1 ;; *) rc=0 ;; esac
tap_check "$rc" "bk --dry-run stop no dice que cerró" "$out"

case "$out" in *137-implementer*) rc=0 ;; *) rc=1 ;; esac
tap_check "$rc" "bk --dry-run stop dice qué tarea cancelaría" "$out"
st=$(jq -r .status "$TD/task.json")
[ "$st" = in_progress ]
tap_check $? "bk --dry-run stop no cancela la tarea" "$st"

# clean --yes con --dry-run: solo muestra
printf '{"pane": "term_99"}' >"$BK_STATE_DIR/muerto.json"
out=$(bk --dry-run clean --yes)
[ -f "$BK_STATE_DIR/muerto.json" ]
tap_check $? "bk --dry-run clean --yes no borra el estado" "$out"
case "$out" in *listo:*) rc=1 ;; *) rc=0 ;; esac
tap_check "$rc" "bk --dry-run clean --yes no dice que limpió" "$out"

# sin --dry-run sigue cerrando (el cambio no rompe el caso normal)
out=$(bk stop w2)
[ "$(viva term_2)" = false ]
tap_check $? "bk stop sin --dry-run cierra la terminal" "$out"

tap_done
