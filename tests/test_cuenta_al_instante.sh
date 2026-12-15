#!/usr/bin/env bash
# La cuenta de Claude de toda la máquina cambia al instante, como Orca: bk account use <cuenta> --global pone sus
# credenciales en la entrada del llavero de ~/.claude ("Claude Code-credentials") y su oauthAccount en ~/.claude.json,
# y los Claude abiertos siguen con ella sin relanzarse. Antes de sacar la que estaba, guarda de vuelta su token (Claude
# lo renueva mientras corre). Con un llavero falso (tests/security_fake.py) y un Herdr falso: nada toca el real.
set -u
exec </dev/null
HERE="$(cd "$(dirname "$0")" && pwd)"; ROOT="$(dirname "$HERE")"
TMP=$(cd "$(mktemp -d)" && pwd -P); trap 'rm -rf "$TMP"' EXIT
unset TMUX TMUX_PANE HC_TERMINAL_ID ORCA_TERMINAL_HANDLE BK_BACKEND BK_ACCOUNT BK_ACCOUNT_CLAUDE BK_ACCOUNT_CODEX CLAUDE_CONFIG_DIR CODEX_HOME \
      BK_PROJECT BK_WS_NAME BK_HC BK_HERDR_APP HERDR_APP_HOME BK_ACCOUNTS_DIR BK_HD_IDS_LOCK BK_CLAUDE_JSON BK_CLAUDE_MAIN
export HOME="$TMP/home" XDG_STATE_HOME="$TMP/state" BK_FORCE=1 BK_BOT=0 HD_FAKE="$TMP/hd" KC_FAKE="$TMP/kc.json" \
       BK_HERDR_WAIT=1 BK_HERDR_OPEN="touch $TMP/opened" BK_RELAUNCH_WAIT=2
mkdir -p "$HOME/.claude" "$TMP/fake" "$HD_FAKE"
for b in app hc; do
  n=$([ $b = app ] && echo herdr-app || echo hc)
  printf '#!/bin/sh\nexec python3 "%s/herdr_fake.py" %s "$@"\n' "$HERE" "$b" >"$TMP/fake/$n"
done
printf '#!/bin/sh\nexec python3 "%s/security_fake.py" "$@"\n' "$HERE" >"$TMP/fake/security"
for b in tmux gh open pgrep lsof; do printf '#!/bin/sh\nexit 1\n' >"$TMP/fake/$b"; done
printf '#!/bin/sh\n[ "$1 $2" = "auth status" ] && echo "{\\"loggedIn\\": true}"\nexit 0\n' >"$TMP/fake/claude"
printf '#!/bin/sh\nexit 0\n' >"$TMP/fake/codex"
chmod +x "$TMP/fake"/*
N=0; FAILED=0
check_eq() { N=$((N+1)); if [ "$1" = "$2" ]; then echo "ok $N - $3"; else echo "not ok $N - $3 (got '$1', want '$2')"; FAILED=$((FAILED+1)); fi; }
has() { case "$1" in *"$2"*) echo si ;; *) echo no ;; esac; }
bk()  { PATH="$TMP/fake:$PATH" BK_BACKEND=herdr "$ROOT/bin/bk" "$@"; }
acc() { PATH="$TMP/fake:$PATH" python3 "$ROOT/lib/accounts.py" "$@"; }
kc()  { jq -r --arg s "$1" '.[$s] // ""' "$KC_FAKE"; }
setkc() { local j; j=$(jq --arg s "$1" --arg v "$2" '.[$s] = $v' "$KC_FAKE") && printf '%s' "$j" >"$KC_FAKE"; }
mail() { jq -r '.oauthAccount.emailAddress // ""' "$1"; }
st()  { jq "$@" "$HD_FAKE/state.json"; }
fst() { local j; j=$(jq "$@" "$HD_FAKE/state.json") && printf '%s' "$j" >"$HD_FAKE/state.json"; }
log() { cat "$HD_FAKE/log" 2>/dev/null; }
slot() { printf 'Claude Code-credentials-%s' "$(printf '%s' "$1" | shasum -a 256 | cut -c1-8)"; }

ACC="$XDG_STATE_HOME/bk/accounts"
RT="Claude Code-credentials"
# La de siempre: su token en la entrada sin sufijo y su mail en ~/.claude.json (con más cosas que no se tocan)
echo "{\"$RT\": \"TOK-A\"}" >"$KC_FAKE"
echo '{"oauthAccount": {"emailAddress": "a@ejemplo.com"}, "theme": "dark", "numStartups": 7}' >"$HOME/.claude.json"
acc new claude trabajo >/dev/null; acc new claude vacia >/dev/null
setkc "$(slot "$ACC/trabajo")" TOK-B
echo '{"oauthAccount": {"emailAddress": "b@ejemplo.com"}}' >"$ACC/trabajo/.claude.json"
REPO="$TMP/proj"; git init -q -b main "$REPO"
git -C "$REPO" -c user.email=t@t -c user.name=t commit -q --allow-empty -m init

# --- cambiar: las credenciales de la elegida van a ~/.claude ---
acc global-use trabajo
check_eq "$(kc "$RT") $(mail "$HOME/.claude.json")" "TOK-B b@ejemplo.com" "global-use: el llavero y ~/.claude.json de ~/.claude pasan a la cuenta elegida"
check_eq "$(jq -c '{theme, numStartups}' "$HOME/.claude.json")" '{"theme":"dark","numStartups":7}' "global-use: el resto de ~/.claude.json queda igual"
check_eq "$(acc live claude) $(acc global claude)" "trabajo trabajo" "global-use: anota cuál está en ~/.claude"
check_eq "$(kc "bk-cuenta-default-claude") $(mail "$ACC/.default-claude.json")" "TOK-A a@ejemplo.com" \
  "global-use: la de siempre queda guardada para volver a ella"

# --- volver: guarda de vuelta el token que Claude renovó mientras corría ---
setkc "$RT" TOK-B2
acc global-use default claude
check_eq "$(kc "$(slot "$ACC/trabajo")") $(kc "$RT") $(mail "$HOME/.claude.json") $(acc live claude)" "TOK-B2 TOK-A a@ejemplo.com default" \
  "volver a la de siempre: guarda el token renovado de la que sale y pone el de la de siempre"
acc global-use trabajo
check_eq "$(kc "$RT")" "TOK-B2" "y otra vez: la cuenta vuelve con su token renovado"
acc global-use default claude

# --- lo que no se pisa ---
acc global-use vacia 2>/dev/null; rc=$?
check_eq "$rc $(kc "$RT") $(acc live claude)" "1 TOK-A default" "una cuenta sin sesión: falla y no cambia nada"
setkc "$RT" TOK-C; echo '{"oauthAccount": {"emailAddress": "c@ejemplo.com"}}' >"$HOME/.claude.json"
out=$(acc global-use trabajo 2>&1)
check_eq "$(kc bk-cuenta-default-claude) $(kc "$RT") $(has "$out" c@ejemplo.com)" "TOK-A TOK-B2 si" \
  "si en ~/.claude hay otra cuenta (un /login a mano), no la guarda encima de la de siempre y avisa"
acc global-use default claude

# --- lanzar: con la global al instante, los chats van sin carpeta propia (así cambian solos) ---
acc global-use trabajo
(cd "$REPO" && bk chat >/dev/null 2>&1)
T=$(st -r 'first(.terms | to_entries[] | select(.value.labels["bk.kind"] == "chat") | .key)')
check_eq "$(st -r --arg t "$T" '.terms[$t].labels["bk.account"] // ""')" "" "un chat nuevo va con ~/.claude, que ya tiene la cuenta global"
check_eq "$(cd "$REPO" && bk account --json | jq -r '.[] | select(.active and .provider == "claude") | .name')" "trabajo" \
  "el panel marca en uso la que está en ~/.claude"

# --- el panel: el chat de ~/.claude cambia solo; uno con carpeta propia se relanza una vez hacia ~/.claude ---
SD="$HOME/.cache/sketchybar/agents"; mkdir -p "$SD"
echo "{\"pane\": \"$T\", \"state\": \"idle\"}" >"$SD/sesion-1.json"
fst --arg t "$T" '.terms[$t].status = {"app": "claude-code", "state": "idle"}'; : >"$HD_FAKE/log"
out=$(cd "$REPO" && bk account use default claude --global --relaunch --terminal "$T" 2>&1); rc=$?
check_eq "$rc $(kc "$RT") $(log | grep -c '^hc send') $(has "$out" "al instante")" "0 TOK-A 0 si" \
  "un chat de ~/.claude no se relanza: cambia al instante"
fst --arg t "$T" '.terms[$t].labels["bk.account"] = "trabajo"'; : >"$HD_FAKE/log"
out=$(cd "$REPO" && bk account use trabajo --global --relaunch --terminal "$T" 2>&1); rc=$?
check_eq "$rc $(log | grep '^hc send' | sed "s#$T#T#" | tr '\n' '|')" \
  "0 hc send T /exit|hc send T env -u CLAUDE_CONFIG_DIR -u BK_ACCOUNT_CLAUDE claude --resume sesion-1|" \
  "un chat con carpeta propia se relanza hacia ~/.claude, retomando la conversación"
check_eq "$(st -r --arg t "$T" '.terms[$t].labels["bk.account"]')" "" "y su etiqueta queda vacía: desde ahí cambia solo"

# --- --account con la que está en ~/.claude: no abre una segunda copia del login ---
check_eq "$(cd "$REPO" && BK_ACCOUNT=trabajo bk chat --suelto >/dev/null 2>&1; st -r '[.terms[] | select(.labels["bk.kind"] == "chat") | .labels["bk.account"] // ""] | last')" "" \
  "--account con la cuenta que está en ~/.claude: va con ~/.claude"

# --- iniciar sesión ---
setkc "$(slot "$ACC/trabajo")" TOK-B3
acc live-reload
check_eq "$(kc "$RT")" "TOK-B3" "live-reload (después de rehacer el login de la que está en ~/.claude): la recarga"

# --- sin llavero (otra máquina): queda como antes, una carpeta por cuenta ---
acc global-use default claude
printf '#!/bin/sh\nexit 1\n' >"$TMP/fake/security"
acc global-use trabajo 2>/dev/null
check_eq "$(acc global claude) $(acc live claude) $(kc "$RT")" "trabajo default TOK-A" "sin llavero: la global se elige igual, sin tocar ~/.claude"
(cd "$REPO" && bk chat --suelto >/dev/null 2>&1)
check_eq "$(st -r '[.terms[] | select(.labels["bk.kind"] == "chat") | .labels["bk.account"] // ""] | last')" "trabajo" \
  "sin llavero: los chats salen con la carpeta de la cuenta, como antes"

echo "1..$N"
[ "$FAILED" -eq 0 ]
