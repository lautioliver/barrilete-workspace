#!/usr/bin/env bash
# shellcheck disable=SC2319,SC2016  # "<condición>; tap_check $?" es el patrón de los tests (tap.sh)
# lib/branches.py: la limpieza no borra en GitHub la rama de un PR abierto, ni cuando no se pudo consultar los PRs.
# Todo en un directorio temporal, con un remoto bare y un gh falso: `--state all` lee prs.json y `--state open` lee
# open.json; sin el archivo que le toca, esa consulta falla.
set -u
HERE="$(cd "$(dirname "$0")" && pwd)"; ROOT="$(dirname "$HERE")"
# shellcheck disable=SC1091  # tap.sh se carga en tiempo de ejecución
. "$ROOT/scripts/agents/tap.sh"
tap_begin "tests/test_branches_pr_abierto.sh"
TMP=$(cd "$(mktemp -d)" && pwd -P)
tap_at_exit 'rm -rf "$TMP"'
unset TMUX TMUX_PANE HC_TERMINAL_ID ORCA_TERMINAL_HANDLE BK_CACHE_DIR XDG_CACHE_HOME GIT_DIR GIT_WORK_TREE
export BK_BACKEND=tmux HOME="$TMP/home" GIT_SSH_COMMAND=false GIT_TERMINAL_PROMPT=0 GIT_CONFIG_GLOBAL="$TMP/gitconfig" BK_PROJECTS="$TMP/proj"
mkdir -p "$HOME" "$TMP/fake"
cat >"$TMP/gitconfig" <<EOC
[user]
  name = t
  email = t@t
[commit]
  gpgsign = false
[init]
  defaultBranch = main
[url "$TMP/remote.git"]
  pushInsteadOf = git@github.com:o/r.git
EOC
cat >"$TMP/fake/gh" <<EOG
#!/bin/sh
[ "\$1 \$2" = "pr list" ] || exit 1
case " \$* " in *" open "*) cat "$TMP/open.json" ;; *) cat "$TMP/prs.json" ;; esac
EOG
chmod +x "$TMP/fake/gh"
REPO="$TMP/proj"
git init -q --bare "$TMP/remote.git"
git init -q "$REPO" && git -C "$REPO" commit -q --allow-empty -m base
git -C "$REPO" remote add origin git@github.com:o/r.git
git -C "$REPO" push -q -u origin main
for b in con-pr sin-red mergeada pr-viejo dos-prs open-falla; do
  git -C "$REPO" checkout -q -b "$b" main && echo "$b" >"$REPO/f-$b" && git -C "$REPO" add . && git -C "$REPO" commit -qm "$b"
  git -C "$REPO" push -q origin "$b"; git -C "$REPO" checkout -q main
done
sha() { git -C "$REPO" rev-parse "$1"; }
on_remote() { git -C "$TMP/remote.git" show-ref -q --verify "refs/heads/$1" && echo si || echo no; }
remove() { PATH="$TMP/fake:$PATH" python3 -c "import sys; sys.path.insert(0, '$ROOT/lib'); import branches as B
print(B.remove('$REPO', '$1', sweep=$2)[1])"; }
python3 -c "import sys; sys.path.insert(0, '$ROOT/lib'); import branches as B
B.note_landed('$REPO', 'con-pr', '$(sha con-pr)'); B.note_landed('$REPO', 'sin-red', '$(sha sin-red)'); B.note_landed('$REPO', 'mergeada', '$(sha mergeada)')
B.note_landed('$REPO', 'pr-viejo', '$(sha pr-viejo)'); B.note_landed('$REPO', 'dos-prs', '$(sha dos-prs)'); B.note_landed('$REPO', 'open-falla', '$(sha open-falla)')"
pr() { printf '{"number":%s,"state":"%s","headRefName":"%s","headRefOid":"%s","url":"u","title":"t"}' "$1" "$2" "$3" "$(sha "$3")"; }

# 1. entró con bk land pero su PR sigue abierto: ni la limpieza ni ctrl+x la borran, y la remota queda
echo "[$(pr 9 OPEN con-pr)]" >"$TMP/prs.json"; cp "$TMP/prs.json" "$TMP/open.json"
out=$(remove con-pr True)
[ "$out" = "con-pr: PR #9 abierto" ]; tap_check $? "sweep no borra una rama que entró con bk land si su PR está abierto" "$out"
out=$(remove con-pr False)
[ "$out" = "con-pr: PR #9 abierto" ]; tap_check $? "borrar a mano tampoco" "$out"
[ "$(on_remote con-pr)" = si ]; tap_check $? "la rama del PR abierto sigue en GitHub" "$(on_remote con-pr)"

# 2. no se pudo consultar los PRs (gh falla, sin caché): la remota se deja
rm -f "$TMP/prs.json" "$TMP/open.json"
out=$(remove sin-red True)
[ "$(on_remote sin-red)" = si ]; tap_check $? "sin poder consultar los PRs no se borra la rama remota" "$(on_remote sin-red)"
[ -n "$(git -C "$REPO" branch --list sin-red)" ]; tap_check $? "ni la local, así la limpieza la retoma cuando haya red" "$out"

# 3. PR mergeado: se limpia como siempre
echo "[$(pr 10 MERGED mergeada)]" >"$TMP/prs.json"; echo "[]" >"$TMP/open.json"
remove mergeada True >/dev/null
[ "$(on_remote mergeada)" = no ]; tap_check $? "con el PR mergeado se borra también en GitHub" "$(on_remote mergeada)"
# 4. un PR abierto que no entra en la lista de los últimos PRs (la de --state all) se ve igual: la lista de los abiertos es aparte
echo "[]" >"$TMP/prs.json"; echo "[$(pr 12 OPEN pr-viejo)]" >"$TMP/open.json"
out=$(remove pr-viejo True)
[ "$out" = "pr-viejo: PR #12 abierto" ]; tap_check $? "un PR abierto fuera de los últimos 200 no se pierde de vista" "$out"
[ "$(on_remote pr-viejo)" = si ]; tap_check $? "su rama sigue en GitHub aunque el PR no esté en la lista de todos" "$(on_remote pr-viejo)"

# 5. dos PRs de la misma rama: gana el abierto aunque el más nuevo esté cerrado
echo "[$(pr 13 OPEN dos-prs),$(pr 14 CLOSED dos-prs)]" >"$TMP/prs.json"; echo "[$(pr 13 OPEN dos-prs)]" >"$TMP/open.json"
out=$(remove dos-prs True)
[ "$out" = "dos-prs: PR #13 abierto" ]; tap_check $? "con dos PRs de la rama, el abierto gana al cerrado más nuevo" "$out"
[ "$(on_remote dos-prs)" = si ]; tap_check $? "la rama de dos PRs, uno abierto, sigue en GitHub" "$(on_remote dos-prs)"

# 6. falla solo la consulta de los abiertos: se trata como sin poder consultar y la remota se deja
echo "[]" >"$TMP/prs.json"; rm -f "$TMP/open.json"
out=$(remove open-falla True)
[ "$(on_remote open-falla)" = si ]; tap_check $? "si falla la consulta de los PRs abiertos no se borra la rama remota" "$(on_remote open-falla)"
[ -n "$(git -C "$REPO" branch --list open-falla)" ]; tap_check $? "ni la local, si falló la consulta de los abiertos" "$out"
tap_done
