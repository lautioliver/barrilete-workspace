#!/usr/bin/env bash
# shellcheck disable=SC2319,SC2164  # "<condición>; tap_check $?" es el patrón de los tests (tap.sh); si cd falla, la trampa ERR de tap.sh corta la corrida
# bk fix mira el candado del worktree antes de lanzar (#1): si lo tiene un agente vivo, se niega y dice quién es.
# Antes reusaba el worktree de la rama del PR sin mirar: lanzaba un segundo implementer sobre el de otro agente.
# Acá bk ve un worktree-lock.sh, un gh y un tmux falsos (primeros en el PATH): no abre nada en tu tmux ni llama a
# GitHub. HOME y el estado de bk viven en una carpeta temporal.
set -u
HERE="$(cd "$(dirname "$0")" && pwd)"; ROOT="$(dirname "$HERE")"
# shellcheck disable=SC1091  # tap.sh se carga en tiempo de ejecución
. "$ROOT/scripts/agents/tap.sh"
tap_begin "tests/test_fix_candado.sh"
TMP=$(mktemp -d); TMP=$(cd "$TMP" && pwd -P)
# shellcheck disable=SC2016  # se expande al salir, no ahora
tap_at_exit 'rm -rf "$TMP"'
unset TMUX TMUX_PANE HC_TERMINAL_ID BK_ACCOUNT BK_ACCOUNT_CLAUDE BK_ACCOUNT_CODEX BK_PROJECT BK_WS_NAME BK_SESSION \
      BK_TASK_DIR WORKTREE_LOCK_AGENT WORKTREE_LOCK_PID GIT_DIR GIT_WORK_TREE
export HOME="$TMP/home" XDG_STATE_HOME="$TMP/state" XDG_CACHE_HOME="$TMP/cache" XDG_CONFIG_HOME="$TMP/config" \
       BK_BACKEND=tmux BK_FORCE=1 BK_BOT=0 PYTHONPYCACHEPREFIX="$TMP/pycache" LOG="$TMP/log" BK_TMP_ROOT="$TMP/t"
mkdir -p "$HOME" "$TMP/fake"
out=""                                  # lo asigna tap_run

# tmux falso: anota la llamada, no hay sesiones y lo que crea es el pane %1 (no abre nada). gh falso: el PR 7 está
# abierto en la rama del worktree.
cat >"$TMP/fake/tmux" <<'EOF'
#!/bin/sh
echo "tmux $1" >> "$LOG"
case "$1" in
  has-session) exit 1 ;;
  new-session|new-window|split-window) echo %1 ;;
esac
exit 0
EOF
printf '#!/bin/sh\necho claude/7-algo\n' >"$TMP/fake/gh"
chmod +x "$TMP/fake/tmux" "$TMP/fake/gh"
export PATH="$TMP/fake:$PATH"

# Un proyecto Barrilete mínimo con el worktree de la rama del PR y un worktree-lock.sh del kit falso, que anota lo
# que le piden y responde lo que diga LOCK_SAYS.
REPO="$TMP/proj"; WT="$TMP/proj-wt/7"
git init -q -b main "$REPO"
mkdir -p "$REPO/scripts/agents"; : >"$REPO/scripts/agents/guardrails.py"
cat >"$REPO/scripts/agents/worktree-lock.sh" <<'EOF'
#!/bin/sh
echo "lock $*" >> "$LOG"
echo "$LOCK_SAYS"
exit "${LOCK_RC:-0}"
EOF
chmod +x "$REPO/scripts/agents/worktree-lock.sh"
git -C "$REPO" add -A; git -C "$REPO" -c user.email=t@t -c user.name=t commit -q -m init
git -C "$REPO" worktree add -q -b claude/7-algo "$WT"
cd "$REPO"

fix() { : >"$LOG"; rm -rf "$XDG_STATE_HOME"; tap_run out 0 sh "$HERE/fixtures/run_rc.sh" "$ROOT/bin/bk" fix 7 "corregí lo que pidió la revisión"; }
lanzo() { awk '/^tmux new-session/{n++} END{print n+0}' "$LOG"; }

export LOCK_SAYS="held: otro (pid 1, since x)"
fix
[ "$(lanzo)" = 0 ]
tap_check $? "bk fix no lanza si el worktree tiene un dueño vivo" "$out"
grep -q "held: otro" <<<"$out"
tap_check $? "bk fix dice quién es el dueño del candado" "$out"
[ "$(tail -n 1 <<<"$out")" = "rc=1" ]
tap_check $? "bk fix sale con 1 si el worktree tiene un dueño vivo" "$out"
grep -qx "lock status $WT" "$LOG"
tap_check $? "bk fix pregunta el candado con status del worktree" "$(cat "$LOG")"
[ "$(awk '/release|claim/{n++} END{print n+0}' "$LOG")" = 0 ]
tap_check $? "bk fix no suelta ni toma el candado de otro" "$(cat "$LOG")"

# El script del candado falla (por ejemplo, no es un worktree de git): no se sabe de quién es, no se lanza, y el
# mensaje dice que no pudo leerlo en vez de inventar un dueño.
export LOCK_SAYS="worktree-lock.sh: no es un worktree de git" LOCK_RC=64
fix
[ "$(lanzo)" = 0 ]
tap_check $? "bk fix no lanza si no pudo leer el candado" "$out"
grep -q "no pude leer el candado" <<<"$out"
tap_check $? "bk fix dice que no pudo leer el candado cuando el script falla" "$out"
[ "$(awk '/dueño vivo/{n++} END{print n+0}' <<<"$out")" = 0 ]
tap_check $? "bk fix no inventa un dueño vivo cuando el script falla" "$out"
export LOCK_RC=0

export LOCK_SAYS=free
fix
[ "$(lanzo)" = 1 ]
tap_check $? "bk fix lanza si el candado está libre" "$out"

export LOCK_SAYS=stale
fix
[ "$(lanzo)" = 1 ]
tap_check $? "bk fix lanza si el dueño del candado murió (stale)" "$out"

# El kit solo tiene el script en el worktree (no en la raíz del proyecto): bk lo busca ahí.
export LOCK_SAYS="held: otro (pid 1, since x)"
mv "$REPO/scripts/agents/worktree-lock.sh" "$TMP/lock.sh"
fix
[ "$(lanzo)" = 0 ]
tap_check $? "bk fix busca el candado en el worktree si la raíz no tiene el script" "$out"
grep -qx "lock status $WT" "$LOG"
tap_check $? "bk fix usa el worktree-lock.sh del worktree si la raíz no lo tiene" "$(cat "$LOG")"

# Sin el script en ninguno de los dos: no hay candado que mirar. Con LOCK_SAYS en held, usar un script que no
# existe (o uno que quedó atrás) frenaría el lanzamiento: el caso falla si bk lo busca de más.
mv "$WT/scripts/agents/worktree-lock.sh" "$TMP/lock-wt.sh"
fix
[ "$(lanzo)" = 1 ]
tap_check $? "bk fix en un kit sin worktree-lock.sh lanza igual" "$out"
mv "$TMP/lock-wt.sh" "$WT/scripts/agents/worktree-lock.sh"
mv "$TMP/lock.sh" "$REPO/scripts/agents/worktree-lock.sh"

# bk run ya queda cubierto por prepare.sh --worktree: toma el candado y, si es de otro agente vivo, se niega.
git init -q --bare "$TMP/origin.git"; git -C "$REPO" remote add origin "$TMP/origin.git"   # bk run hace fetch
mkdir -p "$REPO/.claude/skills/implement-issue"
cat >"$REPO/.claude/skills/implement-issue/prepare.sh" <<'EOF'
#!/bin/sh
echo "prepare $*" >> "$LOG"
echo "held: otro (pid 1, since x)" >&2
exit 1
EOF
chmod +x "$REPO/.claude/skills/implement-issue/prepare.sh"
: >"$LOG"; rm -rf "$XDG_STATE_HOME"
tap_run out 0 sh "$HERE/fixtures/run_rc.sh" "$ROOT/bin/bk" run 7 --role implementer
[ "$(lanzo)" = 0 ]
tap_check $? "bk run no lanza si prepare.sh se niega por el candado de otro" "$out"
grep -q "held: otro" <<<"$out"
tap_check $? "bk run dice quién tiene el candado" "$out"
grep -q "prepare.sh rechazó" <<<"$out"
tap_check $? "bk run se niega por el rechazo de prepare.sh y no por otra cosa" "$out"
grep -qx "prepare 7 --worktree" "$LOG"
tap_check $? "bk run le pide el worktree a prepare.sh" "$(cat "$LOG")"

tap_done
