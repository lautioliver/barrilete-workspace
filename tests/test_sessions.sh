#!/usr/bin/env bash
# shellcheck disable=SC2319  # "<condición>; tap_check $?" es el patrón de los tests (tap.sh)
# bk s y bk revive (lib/sessions.py): qué sesiones están abiertas y en qué terminal de Orca, cómo se muestra una y cómo se
# retoma, y el registro de las que murieron sin avisar. Con un Orca y un bk falsos, y el estado, los transcripts y el
# registro en una carpeta temporal: no toca Orca ni abre chats.
set -u
HERE="$(cd "$(dirname "$0")" && pwd)"; ROOT="$(dirname "$HERE")"
# shellcheck disable=SC1091  # tap.sh se carga en tiempo de ejecución
. "$ROOT/scripts/agents/tap.sh"
tap_begin "tests/test_sessions.sh"
TMP=$(cd "$(mktemp -d)" && pwd -P)
# shellcheck disable=SC2016  # se expande al salir, no ahora
tap_at_exit 'rm -rf "$TMP"'
export HOME="$TMP/home" PYTHONPYCACHEPREFIX="$TMP/pycache" BK_HANDOFF_DIR="$TMP/handoffs"
unset BK_PROJECT WS_CHAT_CMD BK_CHAT_PROVIDER BK_DRY
mkdir -p "$HOME"
# shellcheck source=/dev/null
. "$HERE/orca_fake.sh"; orca_fake "$TMP/fake"
export PATH="$TMP/fake:$PATH"
DIR="$TMP/dir con espacio"; R="$TMP/r"; mkdir -p "$DIR" "$R/state" "$R/projects/-proj"
# bk falso: anota qué le pidieron y con qué proyecto y comando; con bk-falla, falla
cat >"$TMP/bk" <<SH
#!/bin/sh
echo "\$* | \$BK_CHAT_PROVIDER | \$BK_PROJECT | \$WS_CHAT_CMD" >>"$TMP/bk.log"
[ ! -e "$TMP/bk-falla" ]
SH
chmod +x "$TMP/bk"
# term_7 es un chat de bk (proj-2) y term_8 una terminal que bk no abrió
echo '{"n": 8, "terminals": [{"handle": "term_7", "title": "", "worktreePath": "/p", "command": ""}, {"handle": "term_8", "title": "", "worktreePath": "/p", "command": ""}]}' >"$OR_FAKE/state.json"
REG="$HOME/.cache/bk/orca/terminals.json"; mkdir -p "${REG%/*}"
echo '{"term_7": {"kind": "chat", "win": "proj-2", "project": "proj", "wt": "/p"}}' >"$REG"

cat >"$TMP/s.py" <<'PY'
import sys
sys.path.insert(0, sys.argv[1]); import sessions as S
tmp, cmd, a = sys.argv[2], sys.argv[3], sys.argv[4:]
S.BK, S.STATE, S.PROJECTS, S.CACHE, S.DEAD = tmp + "/bk", tmp + "/r/state", tmp + "/r/projects", tmp + "/r/cache.json", tmp + "/r/dead.json"
if cmd == "open":     # las abiertas: sesión:ventana
    print(*sorted(f"{r['sid']}:{r['window'] or 'afuera'}" for r in S.load()[0]))
elif cmd == "recent":
    print(*sorted(r["sid"] for r in S.load()[1]))
elif cmd == "dead":
    print(*[d["sid"] for d in S.dead()])
elif cmd == "enter":   # Enter sobre esa sesión, abierta o reciente
    row = next(r for rows in S.load() for r in rows if r["sid"] == a[0])
    err, after = S.open_row(row)
    print(err or "ok")
    if after:
        after()
elif cmd == "revive":
    print("rc", S.revive(a))
PY
s() { : >"$TMP/bk.log"; : >"$OR_FAKE/log"; tap_run out 0 python3 "$TMP/s.py" "$ROOT/lib" "$TMP" "$@"; }
seed() {   # sid terminal: una sesión con su estado y su transcript
  printf '{"state":"working","pane":"%s","cwd":"%s","ts":1}\n' "$2" "$DIR" >"$R/state/$1.json"
  printf '{"type":"user","cwd":"%s","message":{"content":"hola %s"}}\n' "$DIR" "$1" >"$R/projects/-proj/$1.jsonl"
}
lanzados() { cat "$TMP/bk.log"; }
out=""

# --- abiertas, y Enter sobre cada una ---
seed chat term_7; seed suelta term_8; seed afuera t5; seed vieja term_7; rm "$R/state/vieja.json"
s open
[ "$out" = "afuera:afuera chat:proj-2 suelta:orca" ]; tap_check $? "abiertas: la ventana de bk, «orca» si bk no abrió la terminal, y «afuera» si corre en otra app" "$out"
s recent
[ "$out" = vieja ]; tap_check $? "recientes: las que no tienen estado" "$out"
s enter chat
f=$(awk '/^terminal focus/' "$OR_FAKE/log")
[ "$out $f" = "ok terminal focus --terminal term_7 --json" ]; tap_check $? "Enter sobre una abierta muestra su terminal en Orca" "$out · $f"
[ -z "$(lanzados)" ]; tap_check $? "Enter sobre una abierta no abre otro chat" "$(lanzados)"
s enter afuera
[[ "$out" == *"otra terminal"* ]] && [ -z "$(lanzados)" ]; tap_check $? "Enter sobre una abierta fuera de Orca: lo dice y no la duplica" "$out · $(lanzados)"
s enter vieja
[ "$(lanzados)" = "chat | cc | $DIR | cd '$DIR' && exec claude --resume vieja" ]; tap_check $? "Enter sobre una reciente: un chat de su proyecto con claude --resume en su carpeta" "$(lanzados)"

# --- la terminal que se cerró sin avisar ---
seed cerrada term_9
echo siempre >"$OR_FAKE/list-falla"
s open
[[ "$out" == *cerrada* && -f "$R/state/cerrada.json" ]]; tap_check $? "si Orca no responde no da por muerta a ninguna" "$out"
rm -f "$OR_FAKE/list-falla"
s open
[[ "$out" != *cerrada* && ! -f "$R/state/cerrada.json" ]]; tap_check $? "una sesión cuya terminal ya no está no figura como abierta, y su estado se borra" "$out"
s dead
[ "$out" = cerrada ]; tap_check $? "y queda anotada como muerta" "$out"
[ -f "$R/state/afuera.json" ]; tap_check $? "el estado de una sesión fuera de Orca no se toca"

# --- bk revive ---
seed otra term_9
s revive --dry-run
[[ "$out" == *cerrada* && "$out" == *otra* && "$out" == *"rc 0" ]] && [ -z "$(lanzados)" ]; tap_check $? "revive --dry-run: las lista y no abre nada" "$out"
s revive nada
[[ "$out" == *"rc 1" ]] && [ -z "$(lanzados)" ]; tap_check $? "revive <algo que no está anotado>: error y no abre nada" "$out"
s revive cerr
[ "$(lanzados)" = "chat | cc | $DIR | cd '$DIR' && exec claude --resume cerrada" ]; tap_check $? "revive <principio del id>: retoma solo esa" "$(lanzados)"
s dead
[ "$out" = otra ]; tap_check $? "la retomada sale de la lista" "$out"
: >"$TMP/bk-falla"
s revive
[[ "$out" == *"rc 1" ]]; tap_check $? "revive: si un chat no abre, falla" "$out"
rm "$TMP/bk-falla"
s dead
[ "$out" = otra ]; tap_check $? "y el que no abrió sigue en la lista" "$out"
seed mas term_9
s revive
n=$(awk 'END {print NR}' "$TMP/bk.log")
[ "$n" = 2 ]; tap_check $? "revive sin ids: retoma todas las anotadas" "$(lanzados)"
s revive
[[ "$out" == *"no hay chats muertos anotados"* ]]; tap_check $? "revive sin nada anotado: lo dice" "$out"
seed vuelve term_9
s open
seed vuelve term_7
s dead
[ -z "$out" ]; tap_check $? "una anotada que volvió a abrirse deja de estar muerta" "$out"
seed adios term_9
s revive --forget
[[ "$out" == *"olvidados: 1"* ]] && [ -z "$(lanzados)" ]; tap_check $? "revive --forget: la saca de la lista sin abrir nada" "$out"

tap_done
