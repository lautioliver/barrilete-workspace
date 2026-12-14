#!/usr/bin/env bash
# #72: los agentes que lanza bk escriben lo descartable en una carpeta propia (TMPDIR de su sesión) y
# `bk sueltos` avisa de lo que quedó fuera de lugar, sin borrar ni mover nada.
# Aislado: HOME, la carpeta de descartables y ~/Documents/Codex en una carpeta temporal; tmux falso que anota lo
# que le piden. La carpeta es corta a propósito (un socket de Unix no pasa de ~104 bytes de ruta).
set -u
HERE="$(cd "$(dirname "$0")" && pwd)"; ROOT="$(dirname "$HERE")"
# shellcheck source=/dev/null
. "$ROOT/scripts/agents/tap.sh"
tap_begin "tests/test_sueltos.sh"
TMP=$(cd "$(mktemp -d /tmp/bkt.XXXXXX)" && pwd -P)
# shellcheck disable=SC2016  # se expande al salir
tap_at_exit 'rm -rf "$TMP"'
unset TMUX TMUX_PANE BK_BACKEND BK_ACCOUNT BK_ACCOUNT_CLAUDE BK_TASK_DIR BK_PROJECT BK_TMP_ROOT TMPDIR
export BK_BACKEND=tmux   # su backend, no el de por defecto (lib/checks.sh corre con BK_TEST_STRICT=1, #150)
export HOME="$TMP/h" XDG_STATE_HOME="$TMP/state" BK_FORCE=1 BK_BOT=0 BK_NO_WARM=1 LOG="$TMP/log" LOCK_SAYS=released
export LAYOUT_LOCK="$HOME/.cache/bk/locks/bk-layout-bkzz.lock" BK_CODEX_DIR="$TMP/codex"
mkdir -p "$HOME" "$TMP/fake" "$BK_CODEX_DIR/2026-11-29"
cat >"$TMP/fake/tmux" <<'SH'
#!/bin/sh
echo "$*" >> "$LOG"
case "$1" in
  has-session) exit 1 ;;
  new-session|new-window) echo "%1" ;;
  display-message) [ -d "$LAYOUT_LOCK" ] && echo locked >> "$LOG.lock" ;;
esac
exit 0
SH
chmod +x "$TMP/fake/tmux"
# gh falso que siempre falla: bk sueltos mira GitHub para los worktrees (#80) y la prueba nunca sale a la red
printf '#!/bin/sh\nexit 4\n' >"$TMP/fake/gh"; chmod +x "$TMP/fake/gh"
bk() { PATH="$TMP/fake:$PATH" "$ROOT/bin/bk" "$@"; }
strip() { sed 's/\x1b\[[0-9;]*m//g'; }
# las líneas de <texto> que tienen <palabra>, y cuántas marcan (vieja)
marcadas() { local n; n=$(trap - ERR; grep "$1" <<<"$2" | grep -c '(vieja)') || true; printf '%s' "${n:-0}"; }

# Un proyecto con el kit mínimo y prepare.sh falso (como tests/test_candado.sh)
REPO="$TMP/proj"; WT="$TMP/proj-wt/7"
git init -q -b main "$REPO"; git init -q --bare "$TMP/origin.git"; git -C "$REPO" remote add origin "$TMP/origin.git"
mkdir -p "$REPO/scripts/agents" "$REPO/.claude/skills/implement-issue"; : >"$REPO/scripts/agents/guardrails.py"
cat >"$REPO/.claude/skills/implement-issue/prepare.sh" <<EOF
#!/bin/sh
mkdir -p "$WT"; echo "Worktree: $WT"
EOF
printf '#!/bin/sh\necho released\n' >"$REPO/scripts/agents/worktree-lock.sh"
chmod +x "$REPO/.claude/skills/implement-issue/prepare.sh" "$REPO/scripts/agents/worktree-lock.sh"
git -C "$REPO" add -A; git -C "$REPO" -c user.email=t@t -c user.name=t commit -q -m init

# --- TMPDIR de cada agente ---
: >"$LOG"; (cd "$REPO" && bk run 7 --role implementer >/dev/null 2>&1) || true
T1=$(grep -o 'TMPDIR=[^ ]*' "$LOG" | head -1 | cut -d= -f2- || true)
ROOT_TMP="$HOME/.cache/bk/tmp"
case "$T1" in "$ROOT_TMP"/?*) rc=0 ;; *) rc=1 ;; esac
tap_check "$rc" "bk run: el agente arranca con TMPDIR dentro de la carpeta de descartables" "$T1"
existe=no; [ -n "$T1" ] && [ -d "$T1" ] && existe=sí
c=0; [ "$existe" = sí ] || c=1
tap_check "$c" "bk run: la subcarpeta de la sesión existe al lanzar"
modo=$([ -n "$T1" ] && stat -f %Lp "$T1" 2>/dev/null || true)
c=0; [ "$modo" = 700 ] || c=1
tap_check "$c" "bk run: la subcarpeta es solo del usuario (700)" "$modo"
rm -rf "$XDG_STATE_HOME"; : >"$LOG"; (cd "$REPO" && bk run 7 --role implementer >/dev/null 2>&1) || true
T2=$(grep -o 'TMPDIR=[^ ]*' "$LOG" | head -1 | cut -d= -f2- || true)
distinta=no; [ -n "$T2" ] && [ "$T1" != "$T2" ] && distinta=sí
c=0; [ "$distinta" = sí ] || c=1
tap_check "$c" "bk run: cada sesión tiene su propia subcarpeta" "$T1 vs $T2"
if [ -n "$T1" ] && [ -d "$T1" ]; then
  made=$(TMPDIR="$T1" bash -c 'mktemp -d "${TMPDIR:-/tmp}/x-XXXXXX"')
  case "$made" in "$T1"/x-*) rc=0 ;; *) rc=1 ;; esac
  tap_check "$rc" "mktemp con \${TMPDIR:-/tmp} crea la carpeta en la de la sesión y no en /tmp" "$made"
  rm -rf "$made"
  sock=$(TMPDIR="$T1" python3 -c '
import os, socket
p = os.path.join(os.environ["TMPDIR"], "s.sock")
s = socket.socket(socket.AF_UNIX); s.bind(p); print(len(p.encode()))' 2>&1) && rc=0 || rc=1
  tap_check "$rc" "un socket de Unix dentro del TMPDIR de la sesión se puede abrir" "$sock"
  c=0; [ "${sock:-999}" -lt 90 ] 2>/dev/null || c=1
  tap_check "$c" "la ruta del socket deja margen bajo los 104 bytes" "$sock"
else
  tap_fail "mktemp con \${TMPDIR:-/tmp} crea la carpeta en la de la sesión y no en /tmp" "no hay TMPDIR de sesión"
  tap_fail "un socket de Unix dentro del TMPDIR de la sesión se puede abrir" "no hay TMPDIR de sesión"
  tap_fail "la ruta del socket deja margen bajo los 104 bytes" "no hay TMPDIR de sesión"
fi

# Si la ruta no deja margen para un socket, no se cambia TMPDIR (y se dice)
LARGO="$TMP/$(printf 'x%.0s' $(seq 90))"
rm -rf "$XDG_STATE_HOME"; : >"$LOG"
raw=$(trap - ERR; cd "$REPO" && BK_TMP_ROOT="$LARGO" bk run 7 --role implementer 2>&1) || true; out=$(strip <<<"$raw")
c=0; [ "$(grep -c 'TMPDIR=' "$LOG")" = 0 ] || c=1
tap_check "$c" "bk run con una ruta demasiado larga: no cambia TMPDIR"
c=0; [ "$(grep -c '^new-session' "$LOG")" = 1 ] || c=1
tap_check "$c" "bk run con una ruta demasiado larga: lanza al agente igual"
c=0; [ "$(grep -c 'TMPDIR' <<<"$out")" -ge 1 ] || c=1
tap_check "$c" "bk run con una ruta demasiado larga: lo dice"
c=0; [ ! -e "$LARGO" ] || c=1
tap_check "$c" "bk run con una ruta demasiado larga: no crea la carpeta"

# Un lanzamiento que no sigue (ya hay una tarea activa) no deja una subcarpeta vacía
rm -rf "$HOME/.cache/bk/tmp" "$XDG_STATE_HOME"; (cd "$REPO" && bk run 7 --role implementer >/dev/null 2>&1) || true
antes_n=$(ls "$HOME/.cache/bk/tmp" 2>/dev/null | wc -l | tr -d ' ')
rc=0; (cd "$REPO" && bk run 7 --role implementer >/dev/null 2>&1) || rc=$?
despues_n=$(ls "$HOME/.cache/bk/tmp" 2>/dev/null | wc -l | tr -d ' ')
c=0; [ "$rc" != 0 ] || c=1
tap_check "$c" "bk run con una tarea ya activa: falla" "rc=$rc"
c=0; [ "$antes_n" = 1 ] && [ "$despues_n" = 1 ] || c=1
tap_check "$c" "bk run que falla antes de lanzar: no deja una subcarpeta vacía" "$antes_n -> $despues_n"

# bk --dry-run no crea nada
rm -rf "$HOME/.cache/bk/tmp" "$XDG_STATE_HOME"
(cd "$REPO" && bk --dry-run run 7 --role implementer >/dev/null 2>&1) || true
c=0; [ ! -e "$HOME/.cache/bk/tmp" ] || c=1
tap_check "$c" "bk --dry-run run: no crea la carpeta de descartables"

# El lock del layout no sigue al TMPDIR del agente (si no, dos agentes ya no se excluyen)
mkdir -p "$TMP/otro"; : >"$LOG"; rm -f "$LOG.lock"
TMPDIR="$TMP/otro" bk _layout bkzz >/dev/null 2>&1 || true
c=0; [ -f "$LOG.lock" ] || c=1
tap_check "$c" "bk _layout: el lock está en ~/.cache/bk/locks aunque TMPDIR sea otro"

# --- bk sueltos ---
R2="$TMP/p2"; W2="$TMP/p2-wt"
git init -q -b main "$R2"; git -C "$R2" -c user.email=t@t -c user.name=t commit -q --allow-empty -m init
mkdir -p "$W2"
git -C "$R2" worktree add -q -b registrado "$W2/registrado-ok"
git -C "$R2" worktree add -q -b feat/anidado "$W2/feat/anidado"
git -C "$R2" worktree add -q -b perdido "$W2/desaparecido"; rm -rf "$W2/desaparecido"
git -C "$R2" worktree add -q --detach "$TMP/p2-revision-62-abc123"
printf 'borrador\n' >"$W2/notas-sueltas.md"; : >"$W2/.DS_Store"
mkdir -p "$W2/copia-parcial/src"; printf 'x\n' >"$W2/copia-parcial/src/a.txt"
rm -rf "$HOME/.cache/bk/tmp"; mkdir -p "$HOME/.cache/bk/tmp/s-old000" "$HOME/.cache/bk/tmp/s-new000"
printf 'resto\n' >"$HOME/.cache/bk/tmp/s-old000/f"
touch -t 202001010000 "$HOME/.cache/bk/tmp/s-old000/f" "$HOME/.cache/bk/tmp/s-old000"
aviso() { local r; r=$(trap - ERR; cd "$R2" && bk sueltos "$@" 2>&1) || true; strip <<<"$r"; }
snap() { { find "$TMP/p2" "$W2" "$TMP/p2-revision-62-abc123" "$HOME/.cache/bk" "$BK_CODEX_DIR" | sort; git -C "$R2" worktree list --porcelain; stat -f '%m' "$HOME/.cache/bk/tmp/s-old000" || echo falta; } 2>&1; }
ESC=$(printf '\033')
printf 'x\n' >"$W2/hostil${ESC}[31mrojo"; printf 'x\n' >"$W2/dos
lineas"
ANTES=$(snap)
rc=0; raw=$(trap - ERR; cd "$R2" && bk sueltos 2>&1) || rc=$?; out=$(strip <<<"$raw")
tap_check "$rc" "bk sueltos: sale en 0 aunque haya sueltos (es un aviso)"
c=0; case "$raw" in *"$ESC"*) c=1 ;; esac
tap_check "$c" "bk sueltos: un nombre con una secuencia de escape no llega crudo a la terminal"
c=0; [ "$(grep -c 'dos$' <<<"$raw")" = 0 ] || c=1
tap_check "$c" "bk sueltos: un nombre con salto de línea sigue en una sola línea"
c=0; [ "$(grep -c 'hostil' <<<"$out")" = 1 ] || c=1
tap_check "$c" "bk sueltos: el nombre saneado igual aparece"
c=0; [ "$(grep -c 'notas-sueltas.md' <<<"$out")" = 1 ] || c=1
tap_check "$c" "bk sueltos: lista un archivo suelto dentro de <repo>-wt"
c=0; [ "$(grep -c 'copia-parcial' <<<"$out")" = 1 ] || c=1
tap_check "$c" "bk sueltos: lista una carpeta suelta dentro de <repo>-wt"
c=0; [ "$(grep -c 'registrado-ok' <<<"$out")" = 1 ] || c=1
tap_check "$c" "bk sueltos: lista un worktree registrado con un nombre fuera del modelo (#80)"
c=0; [ "$(grep -c 'feat/anidado' <<<"$out")" = 1 ] || c=1
tap_check "$c" "bk sueltos: lista un worktree registrado dentro de una carpeta (feat/anidado), fuera del modelo (#80)"
c=0; [ "$(grep -c -E '^  [a-z]+ +feat +hace' <<<"$out")" = 0 ] || c=1
tap_check "$c" "bk sueltos: no lista la carpeta feat/ aparte de sus worktrees"
c=0; [ "$(grep -c 'DS_Store' <<<"$out")" = 0 ] || c=1
tap_check "$c" "bk sueltos: ignora .DS_Store"
c=0; [ "$(grep -c 'desaparecido' <<<"$out")" = 1 ] || c=1
tap_check "$c" "bk sueltos: lista un registro de worktree cuya carpeta ya no existe"
c=0; [ "$(grep -c 'revision-62-abc123' <<<"$out")" = 1 ] || c=1
tap_check "$c" "bk sueltos: lista un worktree de revisión al lado del repo"
c=0; [ "$(grep -c 's-old000' <<<"$out")" = 1 ] || c=1
tap_check "$c" "bk sueltos: lista una sesión vieja de la carpeta de descartables"
c=0; [ "$(marcadas s-old000 "$out")" = 1 ] || c=1
tap_check "$c" "bk sueltos: marca la sesión vieja"
c=0; [ "$(grep -c 's-new000' <<<"$out")" = 1 ] || c=1
tap_check "$c" "bk sueltos: lista también la sesión reciente"
c=0; [ "$(marcadas s-new000 "$out")" = 0 ] || c=1
tap_check "$c" "bk sueltos: no marca la sesión reciente"
c=0; [ "$(grep -c -i 'no se borró ni movió nada' <<<"$out")" = 1 ] || c=1
tap_check "$c" "bk sueltos: dice que no tocó nada"
c=0; [ "$(snap)" = "$ANTES" ] || c=1
tap_check "$c" "bk sueltos: no borra, no mueve y no toca nada"
c=0; [ "$(grep -c 'a.txt' <<<"$out")" = 0 ] || c=1
tap_check "$c" "bk sueltos: lista la carpeta suelta entera y no sus archivos"
c=0; [ "$(marcadas s-old000 "$(aviso --dias 100000)")" = 0 ] || c=1
tap_check "$c" "bk sueltos --dias N: cambia desde cuándo una sesión es vieja"
c=0; [ "$(grep -c '2026-11-29' <<<"$out")" = 0 ] || c=1
tap_check "$c" "bk sueltos: sin --codex no mira ~/Documents/Codex"
c=0; [ "$(grep -c '2026-11-29' <<<"$(aviso --codex)")" = 1 ] || c=1
tap_check "$c" "bk sueltos --codex: lista lo que dejó Codex"
c=0; [ "$(snap)" = "$ANTES" ] || c=1
tap_check "$c" "bk sueltos --codex: tampoco toca nada"
c=0; [ "$(grep -c 'comparten' <<<"$out")" -ge 1 ] || c=1
tap_check "$c" "bk sueltos: avisa que el tamaño no es lo que se libera al borrar"

# Un repo sin sueltos: lo dice
R3="$TMP/p3"; git init -q -b main "$R3"; git -C "$R3" -c user.email=t@t -c user.name=t commit -q --allow-empty -m init
rm -rf "$HOME/.cache/bk/tmp"
raw=$(trap - ERR; cd "$R3" && bk sueltos 2>&1) || true; out=$(strip <<<"$raw")
c=0; [ "$(grep -c -i 'nada fuera de lugar' <<<"$out")" = 1 ] || c=1
tap_check "$c" "bk sueltos: sin sueltos, dice que no hay nada fuera de lugar"

# --- ayuda y README ---
help=$(bk --help 2>&1)
c=0; [ "$(grep -c 'sueltos' <<<"$help")" -ge 1 ] || c=1
tap_check "$c" "bk --help nombra el aviso (sueltos)"
c=0; [ "$(grep -c '.cache/bk/tmp' <<<"$help")" -ge 1 ] || c=1
tap_check "$c" "bk --help nombra la carpeta de descartables"
c=0; [ "$(grep -c 'bk sueltos' "$ROOT/README.md")" -ge 1 ] || c=1
tap_check "$c" "README nombra el aviso (bk sueltos)"
c=0; [ "$(grep -c '.cache/bk/tmp' "$ROOT/README.md")" -ge 1 ] || c=1
tap_check "$c" "README nombra la carpeta de descartables"

tap_done
