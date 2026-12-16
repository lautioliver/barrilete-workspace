#!/usr/bin/env bash
# shellcheck disable=SC2319,SC2016  # "<condición>; tap_check $?" es el patrón de los tests (tap.sh); las comillas simples se expanden al salir
# La cuenta de Claude de toda la máquina cambia al instante, como Orca: bk account use <cuenta> --global pone sus
# credenciales en la entrada del llavero de ~/.claude ("Claude Code-credentials") y su oauthAccount en ~/.claude.json,
# y los Claude abiertos siguen con ella sin relanzarse. Antes de sacar la que estaba, guarda de vuelta su token (Claude
# lo renueva mientras corre). Con un llavero falso (tests/security_fake.py) y un Orca falso: nada toca los reales.
set -u
exec </dev/null
HERE="$(cd "$(dirname "$0")" && pwd)"; ROOT="$(dirname "$HERE")"
# shellcheck disable=SC1091  # tap.sh se carga en tiempo de ejecución
. "$ROOT/scripts/agents/tap.sh"
tap_begin "tests/test_cuenta_al_instante.sh"
trap - ERR   # los casos miran el código de salida de comandos que fallan a propósito
TMP=$(cd "$(mktemp -d)" && pwd -P)
# shellcheck disable=SC2016  # se expande al salir, no ahora
tap_at_exit 'rm -rf "$TMP"'
unset ORCA_TERMINAL_HANDLE BK_ACCOUNT BK_ACCOUNT_CLAUDE BK_ACCOUNT_CODEX CLAUDE_CONFIG_DIR CODEX_HOME BK_PROJECT \
      BK_WS_NAME BK_ACCOUNTS_DIR BK_CLAUDE_JSON BK_CLAUDE_MAIN
export HOME="$TMP/home" XDG_STATE_HOME="$TMP/state" BK_FORCE=1 BK_BOT=0 KC_FAKE="$TMP/kc.json"
mkdir -p "$HOME/.claude" "$TMP/fake"
# shellcheck source=/dev/null
. "$HERE/orca_fake.sh"; orca_fake "$TMP/fake"
printf '#!/bin/sh\nexec python3 "%s/security_fake.py" "$@"\n' "$HERE" >"$TMP/fake/security"
for b in gh open pgrep lsof; do printf '#!/bin/sh\nexit 1\n' >"$TMP/fake/$b"; done
printf '#!/bin/sh\n[ "$1 $2" = "auth status" ] && echo "{\\"loggedIn\\": true}"\nexit 0\n' >"$TMP/fake/claude"
printf '#!/bin/sh\nexit 0\n' >"$TMP/fake/codex"
chmod +x "$TMP/fake"/*
check_eq() { local r=0; [ "$1" = "$2" ] || r=1; tap_check "$r" "$3" "got '$1', want '$2'"; }   # el id es el tercero, literal
has() { case "$1" in *"$2"*) echo si ;; *) echo no ;; esac; }
bk()  { PATH="$TMP/fake:$PATH" "$ROOT/bin/bk" "$@"; }
acc() { PATH="$TMP/fake:$PATH" python3 "$ROOT/lib/accounts.py" "$@"; }
kc()  { jq -r --arg s "$1" '.[$s] // ""' "$KC_FAKE"; }
setkc() { local j; j=$(jq --arg s "$1" --arg v "$2" '.[$s] = $v' "$KC_FAKE") && printf '%s' "$j" >"$KC_FAKE"; }
mail() { jq -r '.oauthAccount.emailAddress // ""' "$1"; }
reg() { jq -r 'to_entries | last | .value.account // ""' "$HOME/.cache/bk/orca/terminals.json"; }   # la cuenta del último chat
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
got=$(reg)
[ -z "$got" ] && [[ "$(orca_cmd)" != *CLAUDE_CONFIG_DIR* ]]; tap_check $? "un chat nuevo va con ~/.claude, que ya tiene la cuenta global" "$got · $(orca_cmd)"
check_eq "$(cd "$REPO" && bk account --json | jq -r '.[] | select(.active and .provider == "claude") | .name')" "trabajo" \
  "bk account --json marca en uso la que está en ~/.claude"

# --- lo que le dice a la persona ---
out=$(cd "$REPO" && bk account use default claude --global 2>&1); rc=$?
[ "$rc" = 0 ] && [ "$(kc "$RT")" = TOK-A ] && [[ "$out" == *"al instante"* ]]; tap_check $? "bk account use --global: los chats de ~/.claude cambian al instante, y lo dice" "$rc $out"
acc global-use trabajo

# --- --account con la que está en ~/.claude: no abre una segunda copia del login ---
(cd "$REPO" && BK_ACCOUNT=trabajo bk chat --suelto >/dev/null 2>&1)
got=$(reg)
[ -z "$got" ] && [[ "$(orca_cmd)" == *chats* && "$(orca_cmd)" != *CLAUDE_CONFIG_DIR* ]]; tap_check $? "--account con la cuenta que está en ~/.claude: va con ~/.claude" "$got · $(orca_cmd)"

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
got=$(reg)
[ "$got" = trabajo ] && [[ "$(orca_cmd)" == *"CLAUDE_CONFIG_DIR=$ACC/trabajo"* ]]; tap_check $? "sin llavero: los chats salen con la carpeta de la cuenta, como antes" "$got · $(orca_cmd)"

tap_done
