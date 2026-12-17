#!/usr/bin/env bash
# shellcheck disable=SC2319,SC2016  # "<condición>; tap_check $?" es el patrón de los tests (tap.sh); las comillas simples se expanden al salir
# bk run suelta el candado del worktree antes de lanzar al agente, y bk done suelta el del agente (#5).
# Antes, bk run tomaba el candado (agent-lock del kit) como el proceso que llamó a bk y nadie lo soltaba:
# el agente que lanzaba, o una sesión de review, veía "held" en un worktree que era suyo.
# Acá bk ve un prepare.sh, un worktree-lock.sh y un Orca falsos que anotan lo que les piden.
set -u
HERE="$(cd "$(dirname "$0")" && pwd)"; ROOT="$(dirname "$HERE")"
# shellcheck disable=SC1091  # tap.sh se carga en tiempo de ejecución
. "$ROOT/scripts/agents/tap.sh"
tap_begin "tests/test_candado.sh"
trap - ERR   # los casos miran el código de salida de comandos que fallan a propósito
TMP=$(cd "$(mktemp -d)" && pwd -P)
# shellcheck disable=SC2016  # se expande al salir, no ahora
tap_at_exit 'rm -rf "$TMP"'
unset BK_ACCOUNT BK_ACCOUNT_CLAUDE BK_TASK_DIR WORKTREE_LOCK_AGENT WORKTREE_LOCK_PID
export HOME="$TMP/home" XDG_STATE_HOME="$TMP/state" BK_FORCE=1 BK_BOT=0 LOG="$TMP/log" LOCK_SAYS=released
mkdir -p "$HOME" "$TMP/fake"
# shellcheck source=/dev/null
. "$HERE/orca_fake.sh"; orca_fake "$TMP/fake"
# lo que bk le pide a Orca va al mismo log, para ver el orden
printf '#!/bin/sh\n[ "$2" = create ] && echo "orca terminal create" >> "$LOG"\nexec python3 "%s/orca_fake.py" "$@"\n' "$HERE" >"$TMP/fake/orca"
check_eq() { local r=0; [ "$1" = "$2" ] || r=1; tap_check "$r" "$3" "got '$1', want '$2'"; }   # el id es el tercero, literal

# Un proyecto Barrilete mínimo, con origin, y los dos scripts del kit falsos
REPO="$TMP/proj"; WT="$TMP/proj-wt/7"
git init -q -b main "$REPO"; git init -q --bare "$TMP/origin.git"; git -C "$REPO" remote add origin "$TMP/origin.git"
mkdir -p "$REPO/scripts/agents" "$REPO/.claude/skills/implement-issue"; : >"$REPO/scripts/agents/guardrails.py"
cat >"$REPO/.claude/skills/implement-issue/prepare.sh" <<EOF
#!/bin/sh
echo "prepare \$* agent=\${WORKTREE_LOCK_AGENT:-}" >> "\$LOG"
mkdir -p "$WT"; echo "Worktree: $WT"
EOF
cat >"$REPO/scripts/agents/worktree-lock.sh" <<'EOF'
#!/bin/sh
echo "lock $* agent=${WORKTREE_LOCK_AGENT:-}" >> "$LOG"
echo "$LOCK_SAYS"
EOF
chmod +x "$REPO/.claude/skills/implement-issue/prepare.sh" "$REPO/scripts/agents/worktree-lock.sh"
git -C "$REPO" add -A; git -C "$REPO" -c user.email=t@t -c user.name=t commit -q -m init

bk() { PATH="$TMP/fake:$PATH" "$ROOT/bin/bk" "$@"; }
log() { cat "$LOG" 2>/dev/null; }

# --- bk run ---
: >"$LOG"; (cd "$REPO" && bk run 7 --role implementer >/dev/null 2>&1)
check_eq "$(log | sed -n 1p)" "prepare 7 --worktree agent=7-implementer" "bk run: prepare.sh corre con el nombre de la tarea"
check_eq "$(log | sed -n 2p)" "lock release $WT agent=7-implementer" "bk run: suelta el candado del worktree con ese nombre"
check_eq "$(log | grep -n '^orca' | head -1 | cut -d: -f1)" "3" "bk run: lo suelta antes de lanzar al agente"

rm -rf "$XDG_STATE_HOME" "$OR_FAKE/state.json"; : >"$LOG"
out=$(cd "$REPO" && LOCK_SAYS="held: otro (pid 1, since x)" bk run 7 --role implementer 2>&1); rc=$?
check_eq "$rc" "1" "bk run: si el candado es de otro, no lanza (sale con 1)"
n=$(grep -c "^orca" "$LOG")
[ "$n" = 0 ]; tap_check $? "bk run: si el candado es de otro, no abre nada en Orca" "$n"
check_eq "$(grep -c 'held: otro' <<<"$out")" "1" "bk run: si el candado es de otro, dice quién lo tiene"

rm -rf "$XDG_STATE_HOME" "$OR_FAKE/state.json"; : >"$LOG"; mv "$REPO/scripts/agents/worktree-lock.sh" "$TMP/lock.sh"
(cd "$REPO" && bk run 7 --role implementer >/dev/null 2>&1)
n=$(grep -c "^orca terminal create" "$LOG")
[ "$n" = 1 ]; tap_check $? "bk run: un kit sin worktree-lock.sh se lanza igual" "$n"
mv "$TMP/lock.sh" "$REPO/scripts/agents/worktree-lock.sh"

# --- bk done ---
tarea() { rm -rf "$XDG_STATE_HOME"; python3 "$ROOT/lib/tasks.py" create proj 7-implementer --role implementer --repo "$REPO" --worktree "$WT"; }
: >"$LOG"; T=$(tarea)
out=$(BK_TASK_DIR="$T" bk done blockers 2>&1); rc=$?
check_eq "$rc" "0" "bk done: cierra la tarea"
check_eq "$(log)" "lock release $WT agent=7-implementer" "bk done: suelta el candado del agente con el nombre de la tarea"

: >"$LOG"; out=$(BK_TASK_DIR="$T" bk done blockers 2>&1); rc=$?
check_eq "$rc|$(log)" "64|" "bk done: si no cerró nada (ya estaba cerrada), no toca el candado"

: >"$LOG"; T=$(tarea)
out=$(BK_TASK_DIR="$T" LOCK_SAYS="held: otro (pid 1, since x)" bk done blockers 2>&1); rc=$?
check_eq "$rc" "0" "bk done: un candado de otro no hace fallar el cierre"
check_eq "$(grep -c 'held: otro' <<<"$out")" "1" "bk done: un candado de otro se avisa"

: >"$LOG"; T=$(tarea); rm -rf "$WT"
out=$(BK_TASK_DIR="$T" bk done blockers 2>&1); rc=$?
check_eq "$rc|$(log)" "0|" "bk done: sin worktree (ya borrado) cierra sin tocar el candado"

tap_done
