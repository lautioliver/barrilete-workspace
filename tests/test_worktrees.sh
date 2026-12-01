#!/usr/bin/env bash
# bk run y bk fix lanzan al agente en el worktree que devuelve prepare.sh (ADR-008 del kit: develop/, <N>/),
# sin calcular la ruta por su cuenta (#79). Un prepare.sh, un worktree-lock.sh, un tmux y un gh falsos
# anotan lo que les piden; los repos son temporales.
# shellcheck disable=SC2319  # tap_check recibe $? de la aserción inmediata
set -u
HERE="$(cd "$(dirname "$0")" && pwd)"; ROOT="$(dirname "$HERE")"
# shellcheck disable=SC1091  # tap.sh se carga al correr
. "$ROOT/scripts/agents/tap.sh"
tap_begin "tests/test_worktrees.sh"
TMP=$(cd "$(mktemp -d)" && pwd -P)
# shellcheck disable=SC2016  # se expande al salir, no ahora
tap_at_exit 'rm -rf "$TMP"'
unset TMUX TMUX_PANE BK_ACCOUNT BK_ACCOUNT_CLAUDE BK_TASK_DIR WORKTREE_LOCK_AGENT WORKTREE_LOCK_PID
export BK_BACKEND=tmux BK_TMP_ROOT="$TMP/t" HOME="$TMP/home" XDG_STATE_HOME="$TMP/state" BK_FORCE=1 BK_BOT=0 LOG="$TMP/log" PREP_MODE=ok PREP_BRANCH=claude/9-algo
export TMPDIR="$TMP/tmpdir"
mkdir -p "$HOME" "$TMP/fake" "$TMPDIR"
cat >"$TMP/fake/tmux" <<'FAKE'
#!/bin/sh
echo "tmux $*" >> "$LOG"
exit 1
FAKE
cat >"$TMP/fake/gh" <<'FAKE'
#!/bin/sh
echo "${GH_BRANCH:-}"
FAKE
chmod +x "$TMP/fake/tmux" "$TMP/fake/gh"

# Un proyecto Barrilete mínimo, con origin; prepare.sh devuelve develop/ (o falla con 75 si está ocupado)
REPO="$TMP/proj"; DEV="$TMP/proj-wt/develop"; EPICA="$TMP/proj-wt/50"
tap_run out 0 git init -q -b main "$REPO"
tap_run out 0 git init -q --bare "$TMP/origin.git"
tap_run out 0 git -C "$REPO" remote add origin "$TMP/origin.git"
mkdir -p "$REPO/scripts/agents" "$REPO/.claude/skills/implement-issue"; : >"$REPO/scripts/agents/guardrails.py"
cat >"$REPO/.claude/skills/implement-issue/prepare.sh" <<EOF2
#!/bin/sh
echo "prepare \$* agent=\${WORKTREE_LOCK_AGENT:-}" >> "\$LOG"
# un worktree de verdad en la rama PREP_BRANCH: el que ya la tiene, o develop/ (o el de la épica) nuevo
want() { git -C "$REPO" worktree list --porcelain | awk -v b="refs/heads/\$PREP_BRANCH" '/^worktree /{w=\$2} \$0=="branch "b{print w}'; }
mk() { [ -n "\$(want)" ] || git -C "$REPO" worktree add -q -B "\$PREP_BRANCH" "\$1" >/dev/null 2>&1; }
case "\$PREP_MODE" in
  busy) echo "CANNOT TAKE #\$1: the worktree $DEV is in use. held: otro-agente (pid 1, since x)" >&2; exit 75 ;;
  reject) echo "CANNOT TAKE #\$1: it is assigned to someone else." >&2; exit 1 ;;
  epic) mk "$EPICA"; echo "Worktree: \$(want)" ;;
  *) mk "$DEV"; echo "Worktree: \$(want)" ;;
esac
EOF2
cat >"$REPO/scripts/agents/worktree-lock.sh" <<'EOF2'
#!/bin/sh
echo "lock $* agent=${WORKTREE_LOCK_AGENT:-}" >> "$LOG"
echo released
EOF2
chmod +x "$REPO/.claude/skills/implement-issue/prepare.sh" "$REPO/scripts/agents/worktree-lock.sh"
tap_run out 0 git -C "$REPO" add -A
tap_run out 0 git -C "$REPO" -c user.email=t@t -c user.name=t commit -q -m init

# bk, con el PATH falso, salida en $TMP/o y estado en $TMP/rc: un programa que se espera que falle no pasa por tap_run
cat >"$TMP/runbk.sh" <<'EOF2'
#!/bin/bash
cd "$1" && shift
PATH="$FAKEBIN:$PATH" "$BK" "$@" >"$OUTF" 2>&1
echo $? >"$RCF"
exit 0
EOF2
export FAKEBIN="$TMP/fake" BK="$ROOT/bin/bk" OUTF="$TMP/o" RCF="$TMP/rc"
fresh() { rm -rf "$TMP/proj-wt"; mkdir -p "$TMP/proj-wt"; tap_run out 0 git -C "$REPO" worktree prune; }
runbk() { [ -n "${KEEP:-}" ] || fresh; rm -rf "$XDG_STATE_HOME" "$TMP/rc"; : >"$LOG"; tap_run out 0 bash "$TMP/runbk.sh" "$@"; }
logs() { cat "$LOG"; }
count() { awk -v p="$1" '$0 ~ p {n++} END{print n+0}' "$LOG"; }   # cuántas líneas del log encajan
launched() { awk '$1=="tmux" && $2=="new-session" {for (i=1;i<NF;i++) if ($i=="-c") {print $(i+1); exit}}' "$LOG"; }   # el -c del agente
sueltos() { local d; for d in "$TMP/proj-wt"/*; do [ -e "$d" ] || continue; case "${d##*/}" in develop|50|viejo) ;; *) echo "${d##*/}" ;; esac; done; }   # lo que sobra en <repo>-wt
rcv() { cat "$TMP/rc"; }
outf() { cat "$TMP/o"; }

# --- bk run: en el worktree que devuelve prepare.sh ---
runbk "$REPO" run 7 --role implementer
[ "$(launched)" = "$DEV" ]; tap_check $? "run: lanza al agente en el worktree que informa prepare.sh (develop)"
logs | grep -q "^lock release $DEV agent=7-implementer"; tap_check $? "run: suelta el candado de ese worktree"
[ "$(sueltos | wc -l | tr -d ' ')" = 0 ]; tap_check $? "run: no deja otro worktree en <repo>-wt (solo el que informa prepare.sh)"
PREP_MODE=epic runbk "$REPO" run 7 --role implementer
[ "$(launched)" = "$EPICA" ]; tap_check $? "run: lanza en el worktree de la épica cuando prepare.sh lo informa"

# --- bk run: develop/ ocupado ---
PREP_MODE=busy runbk "$REPO" run 7 --role implementer
[ "$(rcv)" = 1 ]; tap_check $? "run ocupado: sale con 1"
[ "$(count '^tmux new-session')" = 0 ]; tap_check $? "run ocupado: no lanza al agente"
outf | grep -q "ocupado.*otro-agente"; tap_check $? "run ocupado: avisa que el worktree está ocupado y quién lo tiene"
[ "$(outf | awk '/rechazó/ {n++} END{print n+0}')" = 0 ]; tap_check $? "run ocupado: no lo cuenta como un rechazo de las validaciones"
PREP_MODE=reject runbk "$REPO" run 7 --role implementer
outf | grep -q "rechazó #7"; tap_check $? "run rechazado: sigue diciendo que prepare.sh lo rechazó"
[ "$(count '^tmux new-session')" = 0 ]; tap_check $? "run rechazado: no lanza al agente"

# --- bk fix: en el worktree de prepare.sh, sin crear <repo>-wt/pr<n> ---
export GH_BRANCH=claude/9-algo
runbk "$REPO" fix 9 "corregí"
logs | grep -q "^prepare 9 --worktree agent=pr9-implementer"; tap_check $? "fix: pide el worktree a prepare.sh con el issue de la rama"
[ "$(launched)" = "$DEV" ]; tap_check $? "fix: lanza al agente en develop/"
[ "$(sueltos | wc -l | tr -d ' ')" = 0 ]; tap_check $? "fix: no crea <repo>-wt/pr<n> ni otro worktree"
logs | grep -q "^lock release $DEV agent=pr9-implementer"; tap_check $? "fix: suelta el candado de ese worktree con el nombre de la tarea"
PREP_MODE=epic runbk "$REPO" fix 9 "corregí"
[ "$(launched)" = "$EPICA" ]; tap_check $? "fix: usa el worktree de la épica cuando prepare.sh lo informa"
GH_BRANCH=claude/hotfix/9-algo PREP_BRANCH=claude/hotfix/9-algo runbk "$REPO" fix 9 "corregí"
logs | grep -q "^prepare 9 --worktree"; tap_check $? "fix: reconoce la rama de un hotfix (claude/hotfix/<n>-…)"

PREP_MODE=busy runbk "$REPO" fix 9 "corregí"
[ "$(rcv)" = 1 ]; tap_check $? "fix ocupado: sale con 1"
[ "$(count '^tmux new-session')" = 0 ]; tap_check $? "fix ocupado: no lanza al agente"
outf | grep -q "ocupado.*otro-agente"; tap_check $? "fix ocupado: avisa quién tiene el worktree"

# la rama del PR ya está en un worktree: igual pasa por prepare.sh (que toma el candado y lo retoma ahí)
fresh; tap_run out 0 git -C "$REPO" worktree add -q -B claude/9-algo "$TMP/proj-wt/viejo"
KEEP=1 runbk "$REPO" fix 9 "corregí"
logs | grep -q "^prepare 9 --worktree agent=pr9-implementer"; tap_check $? "fix: una rama que ya tiene worktree también pasa por prepare.sh"
[ "$(launched)" = "$TMP/proj-wt/viejo" ]; tap_check $? "fix: la lanza en el worktree donde ya estaba"
# prepare.sh no acepta el issue (de otra persona, bloqueado, cerrado): el PR sigue abierto y se retoma donde está la rama
PREP_MODE=reject KEEP=1 runbk "$REPO" fix 9 "corregí"
[ "$(launched)" = "$TMP/proj-wt/viejo" ]; tap_check $? "fix rechazado: retoma la rama en su worktree"
# sin worktree no hay dónde retomarla
PREP_MODE=reject runbk "$REPO" fix 9 "corregí"
[ "$(rcv)" = 1 ]; tap_check $? "fix rechazado sin worktree: sale con 1"
[ "$(count '^tmux new-session')" = 0 ]; tap_check $? "fix rechazado sin worktree: no lanza al agente"
# prepare.sh dejó el worktree en otra rama que la del PR (el issue tiene un segundo PR): no se lanza
PREP_BRANCH=claude/9-otra runbk "$REPO" fix 9 "corregí"
[ "$(rcv)" = 1 ]; tap_check $? "fix con otra rama en el worktree: sale con 1"
[ "$(count '^tmux new-session')" = 0 ]; tap_check $? "fix con otra rama en el worktree: no lanza al agente"

# una rama sin número de issue y sin worktree: no hay dónde ponerla, y no se inventa uno
GH_BRANCH=otra-rama runbk "$REPO" fix 9 "corregí"
[ "$(rcv)" = 1 ]; tap_check $? "fix sin issue: sale con 1"
[ "$(sueltos | wc -l | tr -d ' ')" = 0 ]; tap_check $? "fix sin issue: no crea ningún worktree"
[ "$(count '^tmux new-session')" = 0 ]; tap_check $? "fix sin issue: no lanza al agente"
GH_BRANCH=otra-rama runbk "$REPO" --dry-run fix 9 "corregí"
[ "$(rcv)" = 1 ]; tap_check $? "fix sin issue --dry-run: también falla, como la corrida de verdad"

# --dry-run no prepara ni crea nada
runbk "$REPO" --dry-run fix 9 "corregí"
[ "$(count '^prepare')" = 0 ]; tap_check $? "fix --dry-run: no corre prepare.sh"
[ "$(sueltos | wc -l | tr -d ' ')" = 0 ]; tap_check $? "fix --dry-run: no crea ningún worktree"
[ "$(rcv)" = 0 ]; tap_check $? "fix --dry-run: sale con 0"
tap_done
