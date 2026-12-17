#!/usr/bin/env bash
# shellcheck disable=SC2319,SC2016  # "<condición>; tap_check $?" es el patrón de los tests (tap.sh); las comillas simples se expanden al salir
# bk account: --json lista las cuentas con su mail y la que está en uso, y agregar una sin nombre la nombra sola
# (claude-2…). La elegida para toda la máquina la prueba tests/test_cuenta_global.sh.
# Con claude/codex falsos: nada toca tus cuentas ni el llavero.
set -u
exec </dev/null   # bk chat pregunta el proveedor si ve una terminal: corrido a mano, el test se quedaba esperando
HERE="$(cd "$(dirname "$0")" && pwd)"; ROOT="$(dirname "$HERE")"
# shellcheck disable=SC1091  # tap.sh se carga en tiempo de ejecución
. "$ROOT/scripts/agents/tap.sh"
tap_begin "tests/test_cuentas.sh"
trap - ERR   # los casos miran el código de salida de comandos que fallan a propósito
TMP=$(cd "$(mktemp -d)" && pwd -P)
# shellcheck disable=SC2016  # se expande al salir, no ahora
tap_at_exit 'rm -rf "$TMP"'
unset ORCA_TERMINAL_HANDLE BK_ACCOUNT BK_ACCOUNT_CLAUDE BK_ACCOUNT_CODEX CLAUDE_CONFIG_DIR CODEX_HOME BK_PROJECT BK_ACCOUNTS_DIR
export HOME="$TMP/home" XDG_STATE_HOME="$TMP/state"
mkdir -p "$HOME" "$TMP/fake"
for b in gh open security; do printf '#!/bin/sh\nexit 1\n' >"$TMP/fake/$b"; done
# claude y codex falsos: auth status dice el mail según la carpeta de la cuenta
printf '#!/bin/sh\n[ "$1 $2" = "auth status" ] || exit 0\nd=${CLAUDE_CONFIG_DIR:-$HOME/.claude}\n[ -f "$d/logged" ] && echo "{\\"loggedIn\\": true, \\"email\\": \\"$(cat "$d/logged")\\"}" || echo "{\\"loggedIn\\": false}"\n' >"$TMP/fake/claude"
printf '#!/bin/sh\n[ "$1 $2" = "login status" ] && { echo "Not logged in"; exit 1; }\nexit 0\n' >"$TMP/fake/codex"
chmod +x "$TMP/fake"/*
check_eq() { local r=0; [ "$1" = "$2" ] || r=1; tap_check "$r" "$3" "got '$1', want '$2'"; }   # el id es el tercero, literal
bk()  { PATH="$TMP/fake:$PATH" "$ROOT/bin/bk" "$@"; }
acc() { PATH="$TMP/fake:$PATH" python3 "$ROOT/lib/accounts.py" "$@"; }

ACC="$XDG_STATE_HOME/bk/accounts"
mkdir -p "$HOME/.claude"; echo yo@ejemplo.com >"$HOME/.claude/logged"
acc new claude trabajo >/dev/null; acc new codex cdx >/dev/null
echo trabajo@ejemplo.com >"$ACC/trabajo/logged"
echo '{"oauthAccount": {"emailAddress": "trabajo@ejemplo.com"}}' >"$ACC/trabajo/.claude.json"
REPO="$TMP/proj"; git init -q -b main "$REPO"
git -C "$REPO" -c user.email=t@t -c user.name=t commit -q --allow-empty -m init

# --- la lista: con el mail y la que está en uso ---
got=$(bk account --json | jq -c 'map([.name, .provider, .logged_in, .who, .active])')
[ "$got" = '[["default","claude",true,"yo@ejemplo.com",true],["default","codex",false,"Not logged in",true],["cdx","codex",false,"Not logged in",false],["trabajo","claude",true,"trabajo@ejemplo.com",false]]' ]
tap_check $? "bk account --json: cada cuenta con su mail; sin elegir, en uso la de siempre" "$got"
got=$(bk account | grep -c 'trabajo@ejemplo.com')
[ "$got" = 1 ]; tap_check $? "bk account: la lista para una persona" "$got"

# --- agregar una cuenta sin nombrarla : se nombra sola y se muestra por su mail ---
check_eq "$(basename "$(acc new claude)") $(basename "$(acc new claude)") $(basename "$(acc new codex)")" "claude-2 claude-3 codex-2" \
  "new sin nombre: claude-2, claude-3…, codex-2 (la de siempre es la 1)"
jwt() { printf 'x.%s.y' "$(printf '{"email": "%s"}' "$1" | base64 | tr -d '=\n' | tr '/+' '_-')"; }
printf '{"tokens": {"id_token": "%s"}}' "$(jwt cdx@ejemplo.com)" >"$ACC/cdx/auth.json"
printf '{"tokens": {"id_token": "roto"}}' >"$ACC/codex-2/auth.json"
check_eq "$(acc email cdx) $(acc email codex-2 || echo nada)" "cdx@ejemplo.com nada" "email de una cuenta de Codex: del id_token de su auth.json; uno roto, nada"
check_eq "$(acc list --json | jq -r '.[] | select(.name == "cdx") | .email')" "cdx@ejemplo.com" "list --json: el mail de las de Codex también"
rm -rf "$ACC/claude-2" "$ACC/claude-3" "$ACC/codex-2"
check_eq "$(bk --dry-run account new claude 2>&1 | grep -c 'crearía una cuenta de claude') $(ls "$ACC" | grep -c claude-)" "1 0" \
  "bk account new claude sin nombre: --dry-run no crea nada"

# --- bk account use: sin --global es del espacio del proyecto; una opción que no existe o una cuenta que no hay, falla ---
for args in "trabajo --nada" "--nada trabajo" "noexiste" ""; do
  # shellcheck disable=SC2086  # args son varias palabras a propósito
  out=$(bk account use $args 2>&1); rc=$?
  [ "$rc" = 1 ]; tap_check $? "bk account use con una opción que no existe, una cuenta que no hay o sin nombre: falla" "use $args → rc=$rc $out"
done
got=$(acc global claude)
[ -z "$got" ] && [ -z "$(acc space "$(basename "$REPO")" claude)" ]; tap_check $? "bk account use que falla no cambia la cuenta" "$got"
out=$(cd "$REPO" && bk account use trabajo 2>&1); rc=$?
[ "$rc" = 0 ] && [ "$(acc space "$(basename "$REPO")" claude)" = trabajo ] && [ -z "$(acc global claude)" ]; tap_check $? "bk account use sin --global: la anota para el espacio del proyecto, no para toda la máquina" "rc=$rc $out"

# --- las cuentas por espacio: list --json --space marca la del espacio; global-use las borra ---
acc space-use proj trabajo >/dev/null
got=$(acc list --json --space proj | jq -c 'map(select(.provider == "claude") | [.name, .active])')
[ "$got" = '[["default",false],["trabajo",true]]' ]; tap_check $? "list --json --space: marca en uso solo la cuenta que eligió ese espacio" "$got"
got=$(acc list --json --space otro | jq -c 'map(select(.provider == "claude") | [.name, .active])')
[ "$got" = '[["default",true],["trabajo",false]]' ]; tap_check $? "list --json --space con otro espacio: en uso la de siempre" "$got"
acc global-use trabajo >/dev/null 2>&1
got=$(acc space proj claude)
[ -z "$got" ]; tap_check $? "global-use borra la cuenta que había elegido cada espacio para esa IA" "space proj claude: '$got'"

tap_done
