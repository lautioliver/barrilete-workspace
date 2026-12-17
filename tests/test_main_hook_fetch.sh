#!/usr/bin/env bash
# shellcheck disable=SC2319  # "<condición>; tap_check $?" es el patrón de los tests (tap.sh)
# El hook de main (githooks/reference-transaction) deja pasar el avance de main cuando el commit nuevo es exactamente
# refs/remotes/origin/main y desciende de main (traer main desde GitHub, #172). Lo demás sigue frenado.
# Repos temporales (un "GitHub" bare y dos clones); no toca ningún repo real.
set -u
HERE="$(cd "$(dirname "$0")" && pwd)"; ROOT="$(dirname "$HERE")"
# shellcheck disable=SC1091  # tap.sh se carga en tiempo de ejecución
. "$ROOT/scripts/agents/tap.sh"
tap_begin "tests/test_main_hook_fetch.sh"
TMP=$(cd "$(mktemp -d)" && pwd -P)
# shellcheck disable=SC2016  # se expande al salir, no ahora
tap_at_exit 'rm -rf "$TMP"'
export HOME="$TMP/home" GIT_CONFIG_GLOBAL=/dev/null GIT_CONFIG_SYSTEM=/dev/null GIT_AUTHOR_NAME=t GIT_AUTHOR_EMAIL=t@t GIT_COMMITTER_NAME=t GIT_COMMITTER_EMAIL=t@t
mkdir -p "$HOME"
unset BK_MAIN_OK BK_LANDING
out=""
# git corre desde Python: sale 0 siempre e imprime "rc=<estado de git>" y lo que git escribió; así un rechazo del hook es una salida
# para comparar y no un crash del test (tap.sh)
PY='import subprocess,sys
r=subprocess.run(["git","-C",sys.argv[1]]+sys.argv[2:],capture_output=True,text=True,input=None)
print("rc=%d"%r.returncode); print(r.stdout+r.stderr)'
g() { tap_run out 0 python3 -I -c "$PY" "$@"; }

# "GitHub" y dos clones: ws (con el hook y main protegido) y other (de donde sale el trabajo nuevo)
git init -q --bare -b main "$TMP/gh.git"
git clone -q "$TMP/gh.git" "$TMP/other" 2>/dev/null
git -C "$TMP/other" checkout -q -b main
echo uno >"$TMP/other/f"; git -C "$TMP/other" add -A; git -C "$TMP/other" commit -qm base; git -C "$TMP/other" push -q origin main
git clone -q "$TMP/gh.git" "$TMP/ws"
mkdir "$TMP/ws/githooks"; cp "$ROOT/githooks/reference-transaction" "$TMP/ws/githooks/"
git -C "$TMP/ws" config core.hooksPath githooks
BASE=$(git -C "$TMP/ws" rev-parse main)
echo dos >"$TMP/other/f"; git -C "$TMP/other" commit -qam dos; git -C "$TMP/other" push -q origin main
echo tres >"$TMP/other/f"; git -C "$TMP/other" commit -qam tres; git -C "$TMP/other" push -q origin main
git -C "$TMP/ws" fetch -q origin
TIP=$(git -C "$TMP/ws" rev-parse origin/main)
MID=$(git -C "$TMP/ws" rev-parse origin/main~1)

g "$TMP/ws" update-ref refs/heads/main "$MID"
grep -q '^rc=128' <<<"$out"; tap_check $? "main a un commit de origin/main que no es la punta: frenado" "$out"

g "$TMP/ws" update-ref refs/heads/main "$TIP"
grep -q '^rc=0' <<<"$out"; tap_check $? "main avanza a exactamente origin/main (fast-forward): pasa" "$out"
[ "$(git -C "$TMP/ws" rev-parse main)" = "$TIP" ]; tap_check $? "y main quedó en la punta de origin/main"

# commits locales: frenados, también si descienden de origin/main
BK_MAIN_OK=1 git -C "$TMP/ws" update-ref refs/heads/main "$TIP"
git -C "$TMP/ws" worktree add -q -b local "$TMP/local" "$TIP"
git -C "$TMP/local" commit -q --allow-empty -m local
LOCAL=$(git -C "$TMP/local" rev-parse HEAD)
g "$TMP/ws" update-ref refs/heads/main "$LOCAL"
grep -q '^rc=128' <<<"$out"; tap_check $? "commit local en main (desciende de origin/main): frenado" "$out"
[ "$(git -C "$TMP/ws" rev-parse main)" = "$TIP" ]; tap_check $? "y main no se movió"

# reescribir main: origin/main no desciende de main
g "$TMP/ws" update-ref refs/heads/main "$BASE"
grep -q '^rc=128' <<<"$out"; tap_check $? "main hacia atrás (no desciende del actual): frenado" "$out"
git -C "$TMP/ws" update-ref refs/remotes/origin/main "$BASE"
g "$TMP/ws" update-ref refs/heads/main "$BASE"
grep -q '^rc=128' <<<"$out"; tap_check $? "main hacia atrás aunque origin/main ya apunte ahí: frenado" "$out"
git -C "$TMP/ws" update-ref refs/remotes/origin/main "$TIP"

# traer y mover main en la misma transacción: el hook todavía ve el origin/main viejo
git -C "$TMP/ws" update-ref refs/remotes/origin/main "$BASE"; BK_MAIN_OK=1 git -C "$TMP/ws" update-ref refs/heads/main "$BASE"
printf 'update refs/remotes/origin/main %s\nupdate refs/heads/main %s\n' "$TIP" "$TIP" >"$TMP/tx"
tap_run out 0 python3 -I -c 'import subprocess,sys
r=subprocess.run(["git","-C",sys.argv[1],"update-ref","--stdin"],stdin=open(sys.argv[2]),capture_output=True,text=True)
print("rc=%d"%r.returncode); print(r.stdout+r.stderr)' "$TMP/ws" "$TMP/tx"
grep -q '^rc=128' <<<"$out"; tap_check $? "mover origin/main y main en la misma transacción: frenado" "$out"

# el flujo real: git fetch y git merge --ff-only origin/main
git -C "$TMP/ws" update-ref refs/remotes/origin/main "$TIP"
git -C "$TMP/ws" fetch -q origin
g "$TMP/ws" merge --ff-only origin/main
grep -q '^rc=0' <<<"$out"; tap_check $? "git fetch y git merge --ff-only origin/main: pasa" "$out"
[ "$(git -C "$TMP/ws" rev-parse main)" = "$TIP" ]; tap_check $? "y main quedó en origin/main, no atrás de los archivos del checkout"

# el mensaje de un bloqueo dice qué correr para traer main
g "$TMP/ws" update-ref refs/heads/main "$LOCAL"
grep -q 'git merge --ff-only origin/main' <<<"$out"; tap_check $? "el bloqueo dice cómo traer main (git fetch y git merge --ff-only origin/main)" "$out"
tap_done
