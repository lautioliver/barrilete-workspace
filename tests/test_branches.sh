#!/usr/bin/env bash
# shellcheck disable=SC2319,SC2016  # "<condición>; tap_check $?" es el patrón de los tests (tap.sh); las comillas simples se expanden al salir
# lib/branches.py (list, rm y sweep): qué rama está terminada y
# cuándo se puede borrar sin perder nada. Todo en un directorio temporal: un repo con su remoto (un repo bare al que
# se llega por pushInsteadOf, así su URL es de github.com), worktrees y un gh falso que contesta desde un archivo.
# Nada toca GitHub: GIT_SSH_COMMAND=false hace fallar cualquier fetch.
set -u
HERE="$(cd "$(dirname "$0")" && pwd)"; ROOT="$(dirname "$HERE")"
# shellcheck disable=SC1091  # tap.sh se carga en tiempo de ejecución
. "$ROOT/scripts/agents/tap.sh"
tap_begin "tests/test_branches.sh"
trap - ERR   # los casos miran el código de salida de comandos que fallan a propósito
TMP=$(cd "$(mktemp -d)" && pwd -P); SLEEPER=""
tap_at_exit '[ -z "$SLEEPER" ] || kill "$SLEEPER" 2>/dev/null; rm -rf "$TMP"'
unset ORCA_TERMINAL_HANDLE BK_CACHE_DIR XDG_CACHE_HOME GIT_DIR GIT_WORK_TREE BK_DRY
export HOME="$TMP/home" XDG_STATE_HOME="$TMP/state" GIT_SSH_COMMAND=false GIT_TERMINAL_PROMPT=0 \
       BK_PROJECTS="$TMP/proj" GIT_CONFIG_GLOBAL="$TMP/gitconfig"
mkdir -p "$HOME" "$TMP/fake"
cat >"$TMP/gitconfig" <<EOF
[user]
  name = t
  email = t@t
[commit]
  gpgsign = false
[init]
  defaultBranch = main
[url "$TMP/remote.git"]
  pushInsteadOf = git@github.com:o/r.git
EOF
cat >"$TMP/fake/gh" <<FAKE
#!/bin/sh
echo "\$*" >>"$TMP/gh.log"
case "\$1 \$2" in "pr list") cat "$TMP/prs.json" ;; *) exit 1 ;; esac
FAKE
printf '#!/bin/sh\nexit 3\n' >"$TMP/lsof-roto"
chmod +x "$TMP/fake"/* "$TMP/lsof-roto"; : >"$TMP/gh.log"
check_eq() { local r=0; [ "$1" = "$2" ] || r=1; tap_check "$r" "$3" "got '$1', want '$2'"; }   # el id es el tercero, literal
br() { PATH="$TMP/fake:$PATH" python3 "$ROOT/lib/branches.py" "$@"; }
row() { br list "$REPO" | jq -r --arg b "$1" '.projects[0].items[] | select(.name == $b) | '"$2"; }
exists() { git -C "$REPO" show-ref -q --verify "refs/heads/$1" && echo si || echo no; }
on_remote() { git -C "$TMP/remote.git" show-ref -q --verify "refs/heads/$1" && echo si || echo no; }
REPO="$TMP/proj"; W="$TMP/proj-wt"

# ---------- un repo con su remoto y ramas en cada estado ----------
git init -q --bare "$TMP/remote.git"
git init -q "$REPO" && git -C "$REPO" commit -q --allow-empty -m base
git -C "$REPO" remote add origin git@github.com:o/r.git
git -C "$REPO" push -q -u origin main
# rama <nombre> [worktree]: un commit propio, subido al remoto
rama() {
  git -C "$REPO" branch "$1" main
  if [ -n "${2:-}" ]; then git -C "$REPO" worktree add -q "$W/$2" "$1"; d="$W/$2"; else d=""; fi
  if [ -n "$d" ]; then (cd "$d" && echo "$1" >"f-$2" && git add . && git commit -qm "$1"); else
    git -C "$REPO" checkout -q "$1" && echo "$1" >"$REPO/f" && git -C "$REPO" add . && git -C "$REPO" commit -qm "$1" && git -C "$REPO" checkout -q main; fi
  git -C "$REPO" push -q origin "$1"
}
rama mergeada m1
rama movida m2
rama abierta m3
rama sucia m4
rama nueva-archivo m5
rama en-uso m6
rama sin-wt
rama cerrada
rama landeada l1
rama landeada-movida l2
git -C "$REPO" worktree add -q -b vacia "$W/v" main    # recién creada: sin commits propios
sha() { git -C "$REPO" rev-parse "$1"; }
# los PRs: mergeada, movida (el PR se mergeó antes del último commit), abierta, sucia, nueva-archivo, en-uso, sin-wt
# y cerrada (sin mergear)
pr() { printf '{"number":%s,"state":"%s","headRefName":"%s","headRefOid":"%s","url":"https://github.com/o/r/pull/%s","title":"PR de %s"}' "$1" "$2" "$3" "$4" "$1" "$3"; }
OLD_MOVIDA=$(sha movida); (cd "$W/m2" && echo más >>f-m2 && git commit -qam "después del merge")
{ echo "["; pr 1 MERGED mergeada "$(sha mergeada)"; echo ","; pr 2 MERGED movida "$OLD_MOVIDA"; echo ",";
  pr 3 OPEN abierta "$(sha abierta)"; echo ","; pr 4 MERGED sucia "$(sha sucia)"; echo ",";
  pr 5 MERGED nueva-archivo "$(sha nueva-archivo)"; echo ","; pr 6 MERGED en-uso "$(sha en-uso)"; echo ",";
  pr 7 MERGED sin-wt "$(sha sin-wt)"; echo ","; pr 8 CLOSED cerrada "$(sha cerrada)"; echo "]"; } >"$TMP/prs.json"
echo cambio >>"$W/m4/f-m4"            # sucia: un cambio sin commitear
echo nuevo >"$W/m5/nuevo.txt"         # nueva-archivo: solo un archivo sin seguir
python3 -c "import sys; sys.path.insert(0, '$ROOT/lib'); import branches as B
B.note_landed('$REPO', 'landeada', '$(sha landeada)'); B.note_landed('$REPO', 'landeada-movida', '$(sha landeada-movida)')"
(cd "$W/l2" && echo más >>f-l2 && git commit -qam "después del land")
(cd "$W/m6/" && exec sleep 60) & SLEEPER=$!
sleep 0.3

# ---------- qué dice de cada una ----------
check_eq "$(br list "$REPO" | jq -r '[.projects[0].items[].name] | index("main")')" "null" "la rama principal no se lista"
check_eq "$(row mergeada '"\(.done) \(.can_rm) \(.how)"')" "true true PR #1 mergeado" "PR mergeado en el mismo commit: terminada y se puede borrar"
check_eq "$(row movida '"\(.done) \(.can_rm)"')" "false false" "PR mergeado pero la rama sumó un commit después: no está terminada"
check_eq "$(row movida .why)" "tiene 2 commits que no están en main" "y dice cuántos commits perdería"
check_eq "$(row abierta '"\(.can_rm) \(.why)"')" "false PR #3 abierto" "PR abierto: no se borra"
check_eq "$(row sucia '"\(.done) \(.can_rm) \(.why)"')" "true false su worktree tiene 1 cambio sin commitear" "terminada con un cambio sin commitear: no se borra"
check_eq "$(row nueva-archivo '"\(.can_rm) \(.dirty)"')" "false 1" "un archivo nuevo sin seguir también frena"
check_eq "$(row en-uso '"\(.can_rm) \(.busy) \(.why)"')" "false true hay un proceso trabajando en su worktree" "un proceso con su carpeta adentro del worktree: no se borra"
check_eq "$(row sin-wt '"\(.done) \(.can_rm) \(.worktree)"')" "true true " "terminada sin worktree: se puede borrar"
check_eq "$(row cerrada '"\(.done) \(.can_rm) \(.pr.state)"')" "false false closed" "PR cerrado sin mergear: no está terminada"
check_eq "$(row landeada '"\(.done) \(.how)"')" "true entró con bk land" "la que entró con bk land, en ese commit: terminada"
check_eq "$(row landeada-movida .done)" "false" "la que entró con bk land y después sumó un commit: no"
check_eq "$(row vacia '"\(.done) \(.contained) \(.can_rm)"')" "false true true" "recién creada (sin commits): no terminada, pero borrarla a mano no pierde nada"
check_eq "$(row mergeada .remote)" "true" "sabe que la del remoto apunta al mismo commit"
check_eq "$(PATH="$TMP/fake:$PATH" BK_CACHE_DIR="$TMP/c2" python3 -c "import sys; sys.path.insert(0, '$ROOT/lib'); import branches as B
print(B.info('$REPO', with_busy=False, busy=None)['items'] and 'ok')")" "ok" "info sin mirar procesos no se cae"

# ---------- la limpieza sola ----------
check_eq "$(PATH="$TMP/lsof-roto:$PATH" br sweep --dry-run >/dev/null; PATH="$TMP/fake:$PATH" python3 -c "
import os, sys; sys.path.insert(0, '$ROOT/lib'); import branches as B, subprocess
real = subprocess.run
def roto(a, **k):
    if a[0] == 'lsof': return subprocess.CompletedProcess(a, 3, '', 'no')
    return real(a, **k)
subprocess.run = roto
print(' '.join(sorted(r['branch'] for r in B.sweep()['removed'])))")" "sin-wt" "si lsof falla no borra ningún worktree (no sabe quién trabaja dónde): solo la terminada sin worktree"
check_eq "$(exists mergeada) $(exists landeada) $(exists sin-wt)" "si si no" "las que tienen worktree siguen"
check_eq "$(br sweep --dry-run | jq -r '[.removed[].branch] | sort | join(" ")')" "landeada mergeada" "sweep --dry-run: solo las terminadas que se pueden borrar"
check_eq "$(exists mergeada) $([ -d "$W/m1" ] && echo wt)" "si wt" "--dry-run no borra nada"
out=$(br sweep)
check_eq "$(jq -r '[.removed[].branch] | sort | join(" ")' <<<"$out") $(jq -r '.failed | length' <<<"$out")" "landeada mergeada 0" "sweep borra las terminadas"
check_eq "$(exists mergeada) $(exists sin-wt) $(exists landeada) $([ -d "$W/m1" ] && echo wt || echo sin-wt)" "no no no sin-wt" "su rama y su worktree ya no están"
check_eq "$(on_remote mergeada) $(on_remote sin-wt)" "no no" "y la del remoto, que apuntaba al mismo commit, tampoco"
check_eq "$(exists movida) $(exists abierta) $(exists sucia) $(exists nueva-archivo) $(exists en-uso) $(exists cerrada) $(exists landeada-movida) $(exists vacia)" "si si si si si si si si" "no toca ninguna de las otras"
check_eq "$(cat "$W/m4/f-m4" | tail -1) $(cat "$W/m5/nuevo.txt")" "cambio nuevo" "lo sin commitear sigue ahí"
check_eq "$(git -C "$REPO" branch --show-current)" "main" "el checkout principal sigue en main"

# ---------- a mano: branches.py rm <repo> <rama> ----------
got=$(br rm "$REPO" abierta 2>&1); rc=$?
[ "$rc $got" = "1 abierta: PR #3 abierto" ]; tap_check $? "rm no borra la de un PR abierto y dice por qué" "$rc $got"
got=$(br rm "$REPO" sucia 2>&1); rc=$?
[ "$rc $got" = "1 sucia: su worktree tiene 1 cambio sin commitear" ]; tap_check $? "rm no borra la que tiene cambios sin commitear" "$rc $got"
check_eq "$(PATH="$TMP/fake:$PATH" python3 -c "import sys; sys.path.insert(0, '$ROOT/lib'); import branches as B
print(B.remove('$REPO', 'vacia', sweep=True)[1])")" "vacia: no está terminada" "la limpieza sola no borra una recién creada aunque se pueda borrar sin perder nada"
git -C "$REPO" branch otra-en-remoto main
git -C "$REPO" push -q origin "$(git -C "$REPO" rev-parse abierta):refs/heads/otra-en-remoto"
br rm "$REPO" otra-en-remoto >/dev/null 2>&1; got="$? $(exists otra-en-remoto) $(on_remote otra-en-remoto)"
[ "$got" = "0 no si" ]; tap_check $? "rm no borra la del remoto si apunta a otro commit" "$got"
br rm "$REPO" vacia >/dev/null 2>&1; got="$? $(exists vacia) $([ -d "$W/v" ] && echo wt || echo sin-wt)"
[ "$got" = "0 no sin-wt" ]; tap_check $? "rm borra una recién creada (no se pierde nada)" "$got"
got=$(br rm "$REPO" no-existe 2>&1); rc=$?
[ "$rc $got" = "1 no existe la rama no-existe" ]; tap_check $? "rm de una rama que no existe" "$rc $got"
got=$(br rm "$REPO" main 2>&1); rc=$?
[ "$rc $got $(exists main)" = "1 no existe la rama main si" ]; tap_check $? "rm nunca toca la principal" "$rc $got"

# ---------- list ----------
got=$(br list "$REPO" | jq -r '.projects[0] | .project + " " + .base + " " + .repo')
[ "$got" = "proj main o/r" ]; tap_check $? "list: el proyecto, su rama principal y su repo" "$got"
got=$(br list "$REPO" | jq -r '[.projects[0].items[].done] | . == (sort | reverse)')
[ "$got" = true ]; tap_check $? "list: las terminadas primero" "$got"

# ---------- bk land anota la rama que entró ----------
python3 -c "import sys; sys.path.insert(0, '$ROOT/lib'); import branches as B; B.note_landed('$REPO', 'x', 'abc')"
check_eq "$(jq -r --arg r "$REPO" '.[$r].x' "$HOME/.cache/bk/landed.json")" "abc" "note_landed guarda la rama y su commit por repo"
check_eq "$(grep -c 'note_landed' "$ROOT/lib/land.py")" "1" "bk land llama a note_landed al entrar"

tap_done
