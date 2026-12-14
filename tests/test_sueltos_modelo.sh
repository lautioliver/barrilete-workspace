#!/usr/bin/env bash
# #80: `bk sueltos` avisa según el modelo de worktrees por épica (ADR-008 del kit): en <repo>-wt/ solo valen develop/,
# <N>/ y <N>-test/ de un issue abierto y review-<pr>-<sufijo>/ de un PR abierto. Todo lo demás es suelto, y
# `cleanup.sh --delete` lo limpia. Sigue sin borrar ni mover nada.
# Aislado: HOME y todo en una carpeta temporal, y `gh` falso (lee su estado de $GH_DB); nunca toca la red ni lo real.
set -u
HERE="$(cd "$(dirname "$0")" && pwd)"; ROOT="$(dirname "$HERE")"
# shellcheck source=/dev/null
. "$ROOT/scripts/agents/tap.sh"
tap_begin "tests/test_sueltos_modelo.sh"
TMP=$(cd "$(mktemp -d /tmp/bkt.XXXXXX)" && pwd -P)
# shellcheck disable=SC2016  # se expande al salir
tap_at_exit 'rm -rf "$TMP"'
unset TMUX TMUX_PANE BK_BACKEND BK_ACCOUNT BK_ACCOUNT_CLAUDE BK_TASK_DIR BK_PROJECT BK_TMP_ROOT TMPDIR GH_FAIL
export BK_BACKEND=tmux   # su backend, no el de por defecto (lib/checks.sh corre con BK_TEST_STRICT=1, #150)
export HOME="$TMP/h" XDG_STATE_HOME="$TMP/state" BK_FORCE=1 BK_BOT=0 BK_NO_WARM=1 BK_CODEX_DIR="$TMP/codex"
export BK_TMP_ROOT="$TMP/descartables" GH_DB="$TMP/gh"
mkdir -p "$HOME" "$TMP/fake" "$GH_DB"
# gh falso: repo view, api repos/o/r/issues/N (open/closed por archivo issue-N; sin archivo, 404) y pr list --head RAMA
cat >"$TMP/fake/gh" <<'SH'
#!/bin/sh
echo "$*" >> "$GH_DB/llamadas"
if [ -n "${GH_FAIL:-}" ]; then echo "gh: sin red" >&2; exit 4; fi
case "$1 $2" in
  "repo view") echo "o/r" ;;
  "api repos/o/r/issues/"*)
    n=${2##*/}
    if [ -f "$GH_DB/issue-$n" ]; then printf '{"state":"%s"}\n' "$(cat "$GH_DB/issue-$n")"
    else echo '{"message":"Not Found","status":"404"}'; exit 1; fi ;;
  "pr list")
    b=$4; f="$GH_DB/pr-$(echo "$b" | tr / _)"
    if [ -f "$f" ]; then cat "$f"; else echo '[]'; fi ;;
  *) echo "gh falso: $*" >&2; exit 9 ;;
esac
SH
chmod +x "$TMP/fake/gh"
bk() { PATH="$TMP/fake:$PATH" "$ROOT/bin/bk" "$@"; }
strip() { sed 's/\x1b\[[0-9;]*m//g'; }

R="$TMP/p"; W="$TMP/p-wt"
git init -q -b main "$R"; git -C "$R" -c user.email=t@t -c user.name=t commit -q --allow-empty -m init
wt() { git -C "$R" worktree add -q -b "$1" "$W/$2"; }
wt develop-b develop
wt b10 10;            echo open >"$GH_DB/issue-10"
wt b10t 10-test;      # <N>-test de la épica abierta
wt b11 11;            echo closed >"$GH_DB/issue-11"
wt b11t 11-test
wt b12 12-arreglo;    echo open >"$GH_DB/issue-12"
wt b13 13;            echo closed >"$GH_DB/issue-13"; echo '[{"state":"OPEN"}]' >"$GH_DB/pr-b13"
wt b14 14;            echo closed >"$GH_DB/issue-14"; echo '[{"state":"MERGED"}]' >"$GH_DB/pr-b14"
wt b50 review-50-abc; echo open >"$GH_DB/issue-50"
wt b51 review-51-abc; echo closed >"$GH_DB/issue-51"
wt b2024 2024-notas
wt bnombre otro-nombre
wt bpr nombre-con-pr; echo '[{"state":"OPEN"}]' >"$GH_DB/pr-bpr"
wt banidado feat/anidado
wt bnl "10
"
wt b99 99999999999
mkdir -p "$W/77"; echo closed >"$GH_DB/issue-77"      # una carpeta que no es un worktree, con nombre de issue
mkdir -p "$W/10-copia"; echo x >"$W/10-copia/a.txt"
mkdir -p "$W/develop-copia"
: >"$GH_DB/llamadas"

snap() { { find "$R" -path "$R/.git" -prune -o -print; find "$W" -path '*/.git' -prune -o -print; git -C "$R" worktree list --porcelain; } | sort; }
ANTES=$(snap)
out=$(cd "$R" && bk sueltos 2>&1 | strip)
# cuántas líneas de <out> son la entrada <nombre> (y, opcional, dicen <texto>)
cuenta() { grep -c -E "^  [a-z]+ +$1 +hace.*${2:-}" <<<"$out"; }
suelto() { c=0; [ "$(cuenta "$1")" = 1 ] || c=1; tap_check "$c" "$2"; }
# lo que no pudo comprobar no promete que cleanup.sh lo borre
sinpromesa() { c=0; [ "$(cuenta "$1" 'cleanup.sh --delete')" = 0 ] || c=1; tap_check "$c" "$2"; }
valido() { c=0; [ "$(cuenta "$1")" = 0 ] || c=1; tap_check "$c" "$2"; }

valido develop "bk sueltos: develop/ es válido"
valido 10 "bk sueltos: <N>/ de un issue abierto es válido"
valido 10-test "bk sueltos: <N>-test/ de un issue abierto es válido"
valido 12-arreglo "bk sueltos: <n>-<desc>/ de un issue abierto no es suelto (enmienda del ADR-008)"
valido 13 "bk sueltos: <n>/ de un issue cerrado con su rama en un PR abierto sigue valiendo"
valido review-50-abc "bk sueltos: review-<pr>-<sufijo>/ de un PR abierto es válido"
suelto 11 "bk sueltos: <N>/ de una épica cerrada es suelto"
suelto 11-test "bk sueltos: <N>-test/ de una épica cerrada es suelto"
suelto 14 "bk sueltos: <n>/ cerrado con su PR mergeado es suelto"
suelto review-51-abc "bk sueltos: review-<pr>-<sufijo>/ de un PR cerrado es suelto"
suelto 2024-notas "bk sueltos: un nombre con dígitos que no es un issue (404) es suelto"
suelto 99999999999 "bk sueltos: un número enorme que GitHub no conoce es suelto"
suelto otro-nombre "bk sueltos: un worktree registrado con otro nombre es suelto"
suelto nombre-con-pr "bk sueltos: un worktree con otro nombre y un PR abierto también es suelto"
suelto feat/anidado "bk sueltos: un worktree registrado dentro de una carpeta (feat/anidado) es suelto"
suelto 77 "bk sueltos: una carpeta con nombre de issue que no es un worktree registrado es suelto"
suelto 10-copia "bk sueltos: una copia de un worktree válido (10-copia, sin registrar) es suelto"
suelto develop-copia "bk sueltos: una copia de develop sin registrar es suelta"
c=0; [ "$(grep -c -E '^  [a-z]+ +10\\x0a' <<<"$out")" = 1 ] || c=1
tap_check "$c" "bk sueltos: una carpeta llamada como un issue pero con un salto de línea es suelta, saneada"

c=0; [ "$(cuenta 11 'cleanup.sh --delete')" = 1 ] || c=1
tap_check "$c" "bk sueltos: la épica cerrada dice que cleanup.sh --delete lo limpia"
c=0; [ "$(cuenta 11 '#11')" = 1 ] || c=1
tap_check "$c" "bk sueltos: la épica cerrada nombra el issue que cerró"
c=0; [ "$(cuenta review-51-abc 'cleanup.sh --delete')" = 1 ] || c=1
tap_check "$c" "bk sueltos: la revisión de un PR cerrado dice que cleanup.sh --delete lo limpia"
c=0; [ "$(cuenta nombre-con-pr 'PR abierto')" = 1 ] || c=1
tap_check "$c" "bk sueltos: un suelto con su rama en un PR abierto dice que cleanup.sh no lo borra"
c=0; [ "$(cuenta 77 'cleanup.sh --delete')" = 0 ] || c=1
tap_check "$c" "bk sueltos: una carpeta que no es worktree no promete que cleanup.sh la borre"
c=0; [ "$(grep -c -i 'cambios sin commitear' <<<"$out")" -ge 1 ] || c=1
tap_check "$c" "bk sueltos: avisa que cleanup.sh no borra lo que tiene cambios o commits sin subir"
c=0; [ "$(grep -c -i 'no se borró ni movió nada' <<<"$out")" = 1 ] || c=1
tap_check "$c" "bk sueltos: sigue diciendo que no tocó nada"
c=0; [ "$(snap)" = "$ANTES" ] || c=1
tap_check "$c" "bk sueltos: no borra ni mueve nada"
c=0; [ "$(grep -c -E '^(repo view [^ ]+ nameWithOwner -q [^ ]+|api repos/o/r/issues/[0-9]+|pr list --head [^ ]+ --state all --json state)$' "$GH_DB/llamadas")" = "$(grep -c . "$GH_DB/llamadas")" ] || c=1
tap_check "$c" "bk sueltos: gh solo se lee (repo view, issues, pr list)"
c=0; [ "$(grep -c '^api repos/o/r/issues/10$' "$GH_DB/llamadas")" = 1 ] || c=1
tap_check "$c" "bk sueltos: pide una sola vez el estado de cada issue"

# gh falla: no se inventa que algo cerró; lo que no depende de gh se sigue avisando
export GH_FAIL=1
out=$(cd "$R" && bk sueltos 2>&1 | strip)
c=0; [ -n "$out" ] || c=1
tap_check "$c" "bk sueltos con gh caído: responde"
sinpromesa 10 "bk sueltos con gh caído: no marca suelto un <N>/ que no pudo comprobar"
sinpromesa 11 "bk sueltos con gh caído: no marca como cerrada una épica que no pudo leer"
sinpromesa review-51-abc "bk sueltos con gh caído: no marca suelta una revisión que no pudo leer"
valido develop "bk sueltos con gh caído: develop/ sigue válido"
suelto 77 "bk sueltos con gh caído: lo que no es worktree registrado sigue suelto"
c=0; [ "$(grep -c -i 'no pude leer' <<<"$out")" -ge 1 ] || c=1
tap_check "$c" "bk sueltos con gh caído: dice que no pudo leer GitHub"
c=0; [ "$(grep -c -i 'nada fuera de lugar' <<<"$out")" = 0 ] || c=1
tap_check "$c" "bk sueltos con gh caído: nunca dice que no hay nada fuera de lugar"
c=0; [ "$(grep -c -E '^  [a-z]+ +11 +hace.*sin leer' <<<"$out")" = 1 ] || c=1
tap_check "$c" "bk sueltos con gh caído: lista lo que no pudo comprobar aparte, como sin leer"

# solo develop/ y épicas abiertas: nada fuera de lugar
unset GH_FAIL
R4="$TMP/q"; W4="$TMP/q-wt"
git init -q -b main "$R4"; git -C "$R4" -c user.email=t@t -c user.name=t commit -q --allow-empty -m init
git -C "$R4" worktree add -q -b qd "$W4/develop"; git -C "$R4" worktree add -q -b q10 "$W4/10"
git -C "$R4" worktree add -q -b q10t "$W4/10-test"
out=$(cd "$R4" && bk sueltos 2>&1 | strip)
c=0; [ "$(grep -c -i 'nada fuera de lugar' <<<"$out")" = 1 ] || c=1
tap_check "$c" "bk sueltos: con develop/ y una épica abierta con su <N>-test/ no hay nada fuera de lugar"

tap_done
