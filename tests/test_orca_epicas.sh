#!/usr/bin/env bash
# shellcheck disable=SC2319  # "<condición>; tap_check $?" es el patrón de los tests (tap.sh)
# El panel Épicas de Orca (orca/plugins/bk-epicas): Orca no pone el issue en la carpeta ni en la rama de sus
# workspaces, así que el worker le pasa a bk _epica el issue vinculado (#N) y la sesión de Claude de cada agente.
# HOME, caché y binarios (gh, bk, orca) falsos en un directorio temporal; no abre Orca.
set -u
HERE="$(cd "$(dirname "$0")" && pwd)"; ROOT="$(dirname "$HERE")"
# shellcheck disable=SC1091  # tap.sh se carga en tiempo de ejecución
. "$ROOT/scripts/agents/tap.sh"
tap_begin "tests/test_orca_epicas.sh"
TMP=$(cd "$(mktemp -d)" && pwd -P)
tap_at_exit 'rm -rf "$TMP"'
export HOME="$TMP/home" BK_CACHE_DIR="$TMP/cache" BK_PROJECTS="$TMP/projects"
unset BK_BACKEND BK_PROJECT GIT_DIR GIT_WORK_TREE
export BK_BACKEND=tmux   # su backend, no el de por defecto (lib/checks.sh corre con BK_TEST_STRICT=1, #150)
mkdir -p "$HOME/.local/bin" "$TMP/fake" "$BK_PROJECTS/p"
# gh falso: #10 es la épica de #11 y de #13; lo demás no tiene épica
cat >"$TMP/fake/gh" <<'FAKE'
#!/bin/sh
case "$2" in
  repos/o/r/issues/11/parent|repos/o/r/issues/13/parent) echo '{"number":10,"title":"La épica","sub_issues_summary":{"completed":1,"total":3}}' ;;
  repos/o/r/issues/10/sub_issues*) echo '[]' ;;
  *) echo "gh: Not Found (HTTP 404)" >&2; exit 1 ;;
esac
FAKE
chmod +x "$TMP/fake/gh"
ep() { PATH="$TMP/fake:$PATH" "$ROOT/bin/bk" _epica "$@"; }

REPO="$TMP/proj"; out=""
tap_run out 0 git init -q -b main "$REPO"
tap_run out 0 git -C "$REPO" remote add origin "git@github.com:o/r.git"
cmd() { jq -cn --arg c "$1" '{type:"assistant",message:{content:[{type:"tool_use",name:"Bash",input:{command:$c}}]}}'; }
cmd "cd $TMP/proj-wt/13 && git status" >"$BK_PROJECTS/p/s9.jsonl"

got=$(ep --json "[[\"$REPO\",\"main\",\"\",\"\",\"s9\"]]" | jq -c 'map([.issue, .epic.number])')
[ "$got" = '[[13,10]]' ]; tap_check $? "_epica --json: la sesión de la consulta (5.º campo) da el issue por la conversación" "$got"
got=$(ep --json "[[\"$REPO\",\"main\",\"#11\",\"\",\"s9\"]]" | jq -c 'map(.issue)')
[ "$got" = '[13]' ]; tap_check $? "_epica --json: la conversación manda sobre el issue vinculado" "$got"
got=$(ep --json "[[\"$REPO\",\"main\",\"#11\",\"\",\"\"]]" | jq -c 'map([.issue, .epic.number])')
[ "$got" = '[[11,10]]' ]; tap_check $? "_epica --json: sin sesión, el #N del issue vinculado" "$got"
got=$(ep --json "[[\"$REPO\",\"main\",\"\",\"\",\"../p/s9\"],[\"$REPO\",\"main\",\"\",\"\",\"*\"]]" | jq -c 'map(.issue)')
[ "$got" = '[null,null]' ]; tap_check $? "_epica --json: una sesión con / o * no se busca como archivo" "$got"

# El worker del plugin (collect) con un Orca falso: qué le pregunta a bk y cómo arma la épica
cat >"$HOME/.local/bin/orca" <<FAKE
#!/bin/sh
[ "\$*" = "worktree list --json" ] || exit 1
echo '{"ok":true,"result":{"worktrees":[{"path":"$TMP/ws/kit","linkedIssue":11},{"path":"$TMP/ws/main","linkedIssue":null,"linkedItems":[]}]}}'
FAKE
cat >"$HOME/.local/bin/bk" <<FAKE
#!/bin/sh
printf '%s\n' "\$3" >"$TMP/bk-args"
echo '[{"issue":11,"repo":"o/r","epic":{"repo":"o/r","number":10,"title":"La épica","done":1,"total":3,"subs":[],"dirs":{},"nolaunch":{}}},{"issue":13,"repo":"o/r","epic":{"repo":"o/r","number":10,"title":"La épica","done":1,"total":3}},{"issue":null,"repo":null,"epic":null}]'
FAKE
chmod +x "$HOME/.local/bin/orca" "$HOME/.local/bin/bk"
mkdir -p "$TMP/ws/kit" "$TMP/ws/main"
cat >"$TMP/collect.mjs" <<'JS'
const [root, tmp] = process.argv.slice(2)
const { collect } = await import(`${root}/orca/plugins/bk-epicas/main.mjs`)
const workspaces = [
  { id: 'w1', name: 'kit', path: `${tmp}/ws/kit`, branch: 'refs/heads/lautioliver/algo', hostId: 'local', status: { state: 'working', terminalCount: 0 } },
  { id: 'w2', name: 'main', path: `${tmp}/ws/main`, branch: 'refs/heads/main', hostId: 'local', status: { state: 'done', terminalCount: 2 } },
]
const orca = { host: { call: async (m, p) => {
  if (m === 'workspace.list') return { workspaces }
  if (m === 'agents.list') return p.workspaceId === 'w2' ? { agents: [{ title: 'Chat', sessionId: 's9' }, { title: 'otro', sessionId: '../x' }, { title: 'sin', sessionId: null }] } : { agents: [] }
  throw new Error(m)
} } }
const res = await collect(orca)
const fs = await import('node:fs')
console.log(fs.readFileSync(`${tmp}/bk-args`, 'utf8').trim())
console.log(JSON.stringify(res.epics.map((e) => [e.key, e.chats.map((c) => [c.workspaceId, c.name, c.issue])])))
JS
c=0; out=$(cd "$TMP" && node "$TMP/collect.mjs" "$ROOT" "$TMP" 2>&1) || c=$?
tap_status "$c" 0
args=$(printf '%s\n' "$out" | sed -n 1p); epics=$(printf '%s\n' "$out" | sed -n 2p)
want="[[\"$TMP/ws/kit\",\"lautioliver/algo\",\"#11\",\"\"],[\"$TMP/ws/main\",\"main\",\"\",\"\",\"s9\"]]"
[ "$args" = "$want" ]; tap_check $? "plugin: a bk le va el issue vinculado como #N y una consulta por agente con sesión válida" "$out"
[ "$epics" = '[["o/r#10",[["w1","kit",11],["w2","main · Chat",13]]]]' ]; tap_check $? "plugin: la épica junta los dos chats, con el título del agente" "$out"

# El CLI de Orca falla (o no está): sigue, sin issues vinculados. Uno falso que falla: el de verdad está en PATH
printf '#!/bin/sh\nexit 1\n' >"$HOME/.local/bin/orca"
c=0; out=$(cd "$TMP" && node --input-type=module -e "
const { linkedIssues } = await import('$ROOT/orca/plugins/bk-epicas/main.mjs')
console.log((await linkedIssues()).size)" 2>&1) || c=$?
[ "$c" = 0 ] && [ "$out" = 0 ]; tap_check $? "plugin: si el CLI de Orca falla, ningún issue vinculado (no falla)" "rc=$c $out"

tap_done
