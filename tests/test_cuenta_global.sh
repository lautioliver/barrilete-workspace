#!/usr/bin/env bash
# shellcheck disable=SC2319,SC2016  # "<condición>; tap_check $?" es el patrón de los tests (tap.sh); las comillas simples se expanden al salir
# La cuenta de toda la máquina: bk account use <cuenta> --global la elige para todo lo que se lance desde ahí.
# Con un Orca falso y claude/codex falsos: nada toca tu Orca, tus cuentas ni el llavero.
set -u
exec </dev/null
HERE="$(cd "$(dirname "$0")" && pwd)"; ROOT="$(dirname "$HERE")"
# shellcheck disable=SC1091  # tap.sh se carga en tiempo de ejecución
. "$ROOT/scripts/agents/tap.sh"
tap_begin "tests/test_cuenta_global.sh"
trap - ERR   # los casos miran el código de salida de comandos que fallan a propósito
TMP=$(cd "$(mktemp -d)" && pwd -P)
# shellcheck disable=SC2016  # se expande al salir, no ahora
tap_at_exit 'rm -rf "$TMP"'
unset ORCA_TERMINAL_HANDLE BK_ACCOUNT BK_ACCOUNT_CLAUDE BK_ACCOUNT_CODEX CLAUDE_CONFIG_DIR CODEX_HOME BK_PROJECT \
      BK_WS_NAME BK_ACCOUNTS_DIR
export HOME="$TMP/home" XDG_STATE_HOME="$TMP/state" BK_FORCE=1 BK_BOT=0
mkdir -p "$HOME" "$TMP/fake"
# shellcheck source=/dev/null
. "$HERE/orca_fake.sh"; orca_fake "$TMP/fake"
for b in gh open pgrep security; do printf '#!/bin/sh\nexit 1\n' >"$TMP/fake/$b"; done
printf '#!/bin/sh\n[ "$1 $2" = "auth status" ] && echo "{\\"loggedIn\\": true}"\nexit 0\n' >"$TMP/fake/claude"
printf '#!/bin/sh\n[ "$1 $2" = "login status" ] && { echo "Logged in"; exit 0; }\nexit 0\n' >"$TMP/fake/codex"
chmod +x "$TMP/fake"/*
check_eq() { local r=0; [ "$1" = "$2" ] || r=1; tap_check "$r" "$3" "got '$1', want '$2'"; }   # el id es el tercero, literal
bk()  { PATH="$TMP/fake:$PATH" "$ROOT/bin/bk" "$@"; }
acc() { PATH="$TMP/fake:$PATH" python3 "$ROOT/lib/accounts.py" "$@"; }

ACC="$XDG_STATE_HOME/bk/accounts"
acc new claude trabajo >/dev/null; acc new codex cdx >/dev/null
REPO="$TMP/proj"; git init -q -b main "$REPO"
git -C "$REPO" -c user.email=t@t -c user.name=t commit -q --allow-empty -m init

# --- la cuenta global en accounts.py ---
check_eq "$(acc global claude)|$(acc global codex)" "|" "sin elegir: la de siempre en las dos IA"
acc global-use trabajo
check_eq "$(acc global claude)|$(acc global codex)" "trabajo|" "global-use: solo cambia la IA de esa cuenta"
check_eq "$(acc list --json | jq -c '[.[] | select(.active) | .name + ":" + .provider]')" '["default:codex","trabajo:claude"]' \
  "list --json: marca la global de cada IA"
acc global-use default claude
check_eq "$(acc global claude)" "" "global-use default claude: vuelve a la de siempre"
acc global-use nada 2>/dev/null; check_eq "$?" "1" "global-use de una cuenta que no existe: falla"

# --- bk account use --global: lo que se lance usa esa cuenta ---
(cd "$REPO" && bk account use trabajo --global >/dev/null 2>&1)
check_eq "$(acc global claude)" "trabajo" "bk account use --global: queda para toda la máquina"
(cd "$REPO" && bk chat >/dev/null 2>&1)
cta=$(jq -r 'to_entries | last | .value.account' "$HOME/.cache/bk/orca/terminals.json")
[ "$cta" = trabajo ] && [[ "$(orca_cmd)" == *"CLAUDE_CONFIG_DIR=$ACC/trabajo"* ]]; tap_check $? "un chat nuevo sale con la cuenta global" "$cta · $(orca_cmd)"
(cd "$REPO" && BK_ACCOUNT=default bk chat >/dev/null 2>&1)
[[ "$(orca_cmd)" != *CLAUDE_CONFIG_DIR* ]]; tap_check $? "--account le gana a la global" "$(orca_cmd)"
(cd "$REPO" && BK_ACCOUNT_CLAUDE=default bk chat >/dev/null 2>&1)
[[ "$(orca_cmd)" != *CLAUDE_CONFIG_DIR* ]]; tap_check $? "la cuenta de la terminal le gana a la global" "$(orca_cmd)"
(cd "$REPO" && bk --dry-run account use default claude --global >/dev/null 2>&1)
check_eq "$(acc global claude)" "trabajo" "--dry-run --global: no cambia nada"

(cd "$REPO" && bk account use cdx --global >/dev/null 2>&1)
got="$(acc global claude)|$(acc global codex)"
[ "$got" = "trabajo|cdx" ]; tap_check $? "bk account use de una cuenta de Codex: cambia la de Codex y no la de Claude" "$got"
(cd "$REPO" && bk account use default claude --global >/dev/null 2>&1)
got="$(acc global claude)|$(acc global codex)"
[ "$got" = "|cdx" ]; tap_check $? "bk account use default claude --global: vuelve a la de siempre solo en Claude" "$got"

tap_done
