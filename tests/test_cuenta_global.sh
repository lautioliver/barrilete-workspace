#!/usr/bin/env bash
# La cuenta de toda la máquina (panel Cuentas, como Orca): bk account use <cuenta> --global la elige para todo lo que
# se lance, en cualquier espacio (borra la que hubiera elegido cada espacio para esa IA), y con --relaunch --terminal tX
# relanza el chat de esa terminal con ella, sea de Claude (claude --resume) o de Codex (codex resume).
# Con un Herdr falso (tests/herdr_fake.py) y claude/codex/lsof falsos: nada toca tu Herdr, tus cuentas ni el llavero.
set -u
exec </dev/null
HERE="$(cd "$(dirname "$0")" && pwd)"; ROOT="$(dirname "$HERE")"
TMP=$(cd "$(mktemp -d)" && pwd -P); trap 'rm -rf "$TMP"' EXIT
unset TMUX TMUX_PANE HC_TERMINAL_ID ORCA_TERMINAL_HANDLE BK_BACKEND BK_ACCOUNT BK_ACCOUNT_CLAUDE BK_ACCOUNT_CODEX CLAUDE_CONFIG_DIR CODEX_HOME \
      BK_PROJECT BK_WS_NAME BK_HC BK_HERDR_APP HERDR_APP_HOME BK_ACCOUNTS_DIR BK_HD_IDS_LOCK
export HOME="$TMP/home" XDG_STATE_HOME="$TMP/state" BK_FORCE=1 BK_BOT=0 HD_FAKE="$TMP/hd" \
       BK_HERDR_WAIT=1 BK_HERDR_OPEN="touch $TMP/opened" BK_RELAUNCH_WAIT=2
mkdir -p "$HOME" "$TMP/fake" "$HD_FAKE"
for b in app hc; do
  n=$([ $b = app ] && echo herdr-app || echo hc)
  printf '#!/bin/sh\nexec python3 "%s/herdr_fake.py" %s "$@"\n' "$HERE" "$b" >"$TMP/fake/$n"
done
for b in tmux gh open pgrep security; do printf '#!/bin/sh\nexit 1\n' >"$TMP/fake/$b"; done
printf '#!/bin/sh\n[ "$1 $2" = "auth status" ] && echo "{\\"loggedIn\\": true}"\nexit 0\n' >"$TMP/fake/claude"
printf '#!/bin/sh\n[ "$1 $2" = "login status" ] && { echo "Logged in"; exit 0; }\nexit 0\n' >"$TMP/fake/codex"
# lsof falso: el Codex de pid 4242 tiene abierto el registro de su sesión
SID=0199aaaa-bbbb-7ccc-8ddd-eeeeffff0000
printf '#!/bin/sh\ncase "$*" in *4242*) echo p4242; echo "n%s/.codex/sessions/2026/12/04/rollout-2026-12-04T10-00-00-%s.jsonl" ;; esac\n' "$HOME" "$SID" >"$TMP/fake/lsof"
chmod +x "$TMP/fake"/*
N=0; FAILED=0
check_eq() { N=$((N+1)); if [ "$1" = "$2" ]; then echo "ok $N - $3"; else echo "not ok $N - $3 (got '$1', want '$2')"; FAILED=$((FAILED+1)); fi; }
has() { case "$1" in *"$2"*) echo si ;; *) echo no ;; esac; }
bk()  { PATH="$TMP/fake:$PATH" BK_BACKEND=herdr "$ROOT/bin/bk" "$@"; }
acc() { PATH="$TMP/fake:$PATH" python3 "$ROOT/lib/accounts.py" "$@"; }
st()  { jq "$@" "$HD_FAKE/state.json"; }
fst() { local j; j=$(jq "$@" "$HD_FAKE/state.json") && printf '%s' "$j" >"$HD_FAKE/state.json"; }
log() { cat "$HD_FAKE/log" 2>/dev/null; }

ACC="$XDG_STATE_HOME/bk/accounts"
acc new claude trabajo >/dev/null; acc new codex cdx >/dev/null
REPO="$TMP/proj"; git init -q -b main "$REPO"
git -C "$REPO" -c user.email=t@t -c user.name=t commit -q --allow-empty -m init

# --- la cuenta global en accounts.py ---
check_eq "$(acc global claude)|$(acc global codex)" "|" "sin elegir: la de siempre en las dos IA"
acc space-use proj trabajo; acc space-use otro trabajo; acc space-use otro cdx
acc global-use trabajo
check_eq "$(acc global claude)|$(acc global codex)" "trabajo|" "global-use: solo cambia la IA de esa cuenta"
check_eq "$(acc space proj claude)|$(acc space otro claude)|$(acc space otro codex)" "||cdx" \
  "global-use: borra la de Claude que había elegido cada espacio, no la de Codex"
check_eq "$(acc list --json | jq -c '[.[] | select(.active) | .name + ":" + .provider]')" '["default:codex","trabajo:claude"]' \
  "list --json sin espacio: marca la global de cada IA"
check_eq "$(acc list --json --space otro | jq -c '[.[] | select(.active) | .name + ":" + .provider]')" '["cdx:codex","trabajo:claude"]' \
  "list --json con espacio: la del espacio gana a la global"
acc global-use default claude
check_eq "$(acc global claude)" "" "global-use default claude: vuelve a la de siempre"
acc global-use nada 2>/dev/null; check_eq "$?" "1" "global-use de una cuenta que no existe: falla"
acc space-use otro default

# --- bk account use --global: lo que se lance en cualquier espacio usa esa cuenta ---
acc space-use proj default
(cd "$REPO" && bk account use trabajo --global >/dev/null 2>&1)
check_eq "$(acc global claude)" "trabajo" "bk account use --global: queda para toda la máquina"
(cd "$REPO" && bk chat >/dev/null 2>&1)
T=$(st -r 'first(.terms | to_entries[] | select(.value.labels["bk.kind"] == "chat") | .key)')
check_eq "$(st -r --arg t "$T" '.terms[$t].labels["bk.account"]')" "trabajo" "un chat nuevo sale con la cuenta global"
(cd "$REPO" && bk --dry-run account use default claude --global >/dev/null 2>&1)
check_eq "$(acc global claude)" "trabajo" "--dry-run --global: no cambia nada"

# --- relanzar el chat de Claude que mirás con la global ---
SD="$HOME/.cache/sketchybar/agents"; mkdir -p "$SD"
echo "{\"pane\": \"$T\", \"state\": \"idle\"}" >"$SD/sesion-1.json"
fst --arg t "$T" '.terms[$t].status = {"app": "claude-code", "state": "idle"}'; : >"$HD_FAKE/log"
out=$(cd "$REPO" && bk account use default claude --global --relaunch --terminal "$T" 2>&1); rc=$?
check_eq "$rc $(acc global claude)" "0 " "--global --relaunch --terminal: la global vuelve a la de siempre"
check_eq "$(log | grep '^hc send' | tail -1 | sed "s#$T#T#")" "hc send T env -u CLAUDE_CONFIG_DIR -u BK_ACCOUNT_CLAUDE claude --resume sesion-1" \
  "--global --relaunch --terminal: relanza ese Claude, retomando su conversación"
# Elegir una de Codex con un Claude enfrente: el Claude no se toca
fst --arg t "$T" '.terms[$t].status = {"app": "claude-code", "state": "idle"}'; : >"$HD_FAKE/log"
out=$(cd "$REPO" && bk account use cdx --global --relaunch --terminal "$T" 2>&1); rc=$?
check_eq "$rc $(acc global codex) $(log | grep -c '^hc send')" "0 cdx 0" "una cuenta de Codex con un Claude enfrente: cambia la global y no toca el Claude"

# --- relanzar un chat de Codex: sale y vuelve con codex resume <sesión> ---
fst --arg t "$T" '.terms[$t].status = {"app": "codex", "state": "idle"} | .terms[$t].labels["bk.account"] = "" | .terms[$t].pid = 4242'
: >"$HD_FAKE/log"
out=$(cd "$REPO" && bk account use cdx --global --relaunch --terminal "$T" 2>&1); rc=$?
check_eq "$rc $(log | grep '^hc send' | sed "s#$T#T#" | tr '\n' '|')" \
  "0 hc send T /exit|hc send T env CODEX_HOME=$ACC/cdx BK_ACCOUNT_CODEX=cdx codex resume $SID|" \
  "Codex: sale con /exit y vuelve con la cuenta, retomando la sesión que tenía abierta"
check_eq "$(st -r --arg t "$T" '.terms[$t].labels["bk.account"]')" "cdx" "Codex: la etiqueta dice la cuenta nueva"
fst --arg t "$T" '.terms[$t].status = {"app": "codex", "state": "idle"}'; : >"$HD_FAKE/log"
(cd "$REPO" && bk account use default codex --global --relaunch --terminal "$T" >/dev/null 2>&1)
check_eq "$(log | grep '^hc send' | tail -1 | sed "s#$T#T#")" "hc send T env -u CODEX_HOME -u BK_ACCOUNT_CODEX codex resume $SID" \
  "Codex a la de siempre: sin CODEX_HOME"
fst --arg t "$T" '.terms[$t].status = {"app": "codex", "state": "working"}'; : >"$HD_FAKE/log"
out=$(cd "$REPO" && bk account use cdx --global --relaunch --terminal "$T" 2>&1)
check_eq "$(acc global codex) $(log | grep -c '^hc send') $(has "$out" trabajando)" "cdx 0 si" "Codex trabajando: no lo toca y avisa"
fst --arg t "$T" '.terms[$t].status = {"app": "codex", "state": "idle"} | .terms[$t].labels["bk.account"] = "" | .terms[$t].pid = 7'; : >"$HD_FAKE/log"
out=$(cd "$REPO" && bk account use cdx --global --relaunch --terminal "$T" 2>&1)
check_eq "$(log | grep -c '^hc send') $(has "$out" "conversación")" "0 si" "Codex sin sesión conocida: no lo cierra"

# --- el panel ---
check_eq "$(grep -c '"--global"' "$ROOT/herdr/mods/hub/cuentas.js")" "1" "el panel Cuentas elige la cuenta para toda la máquina"
check_eq "$(grep -c 'a.provider === "claude" && this.chat' "$ROOT/herdr/mods/hub/cuentas.js")" "0" "el panel relanza también chats de Codex"

# «Agregar una cuenta…» y el login abren bk en una terminal sobre la ventana (termPopup(panel, nombre, cmd, carpeta, tamaño))
got=$(node --input-type=module - "$ROOT" <<'JS' 2>&1
import fs from 'node:fs';
const src = fs.readFileSync(`${process.argv[2]}/herdr/mods/hub/cuentas.js`, 'utf8')
  .replace(/^import .*;$/gm, '').replace('export default class', 'return class');
const pops = [];
const Cuentas = new Function('div', 'h_flex', 'focused', 'agents', 'notify', 'Panel', 'rank', 'bk', 'lit', 'pill', 'termPopup',
  'bin', 'lastLine', 'clean', 'cwd', src)(
  null, null, () => null, () => [], () => {}, class { close() { this.closed = (this.closed || 0) + 1; } }, () => [],
  async () => ({}), null, null, (...a) => { pops.push(a); a[0]?.close(); }, () => '/repo/bin/bk', (s) => s, (s) => s, () => '/proj');
const c = new Cuentas();
c.add('claude'); c.login({ name: 'default', provider: 'codex' }); c.login({ name: 'trabajo', provider: 'claude' });
console.log(JSON.stringify([pops.map((p) => [p[0] === c, ...p.slice(1)]), c.closed]));
JS
)
check_eq "$got" '[[[true,"cuentas","'"'"'/repo/bin/bk'"'"' account new claude","/proj",[0.7,0.6]],[true,"cuentas","'"'"'/repo/bin/bk'"'"' account login default codex","/proj",[0.7,0.6]],[true,"cuentas","'"'"'/repo/bin/bk'"'"' account login '"'"'trabajo'"'"'","/proj",[0.7,0.6]]],3]' \
  "panel: agregar y volver a iniciar sesión abren bk account new/login en una terminal sobre la ventana"

echo "1..$N"
[ "$FAILED" -eq 0 ]
