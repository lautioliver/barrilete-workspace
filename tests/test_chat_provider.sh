#!/usr/bin/env bash
# shellcheck disable=SC2319,SC2164  # "<condición>; tap_check $?" es el patrón de los tests (tap.sh); si cd falla, la trampa ERR de tap.sh corta la corrida
# El proveedor del chat: BK_CHAT_PROVIDER fija el comando que abre (#48) y `bk chat --suelto` abre el
# proveedor elegido con su cuenta, no claude fijo (#47). Con un Orca falso que anota lo que le piden: no abre
# nada en el tuyo. Las cuentas viven en una carpeta temporal (XDG_STATE_HOME).
set -u
HERE="$(cd "$(dirname "$0")" && pwd)"; ROOT="$(dirname "$HERE")"
# shellcheck disable=SC1091  # tap.sh se carga en tiempo de ejecución
. "$ROOT/scripts/agents/tap.sh"
tap_begin "tests/test_chat_provider.sh"
TMP=$(mktemp -d); TMP=$(cd "$TMP" && pwd -P)
# shellcheck disable=SC2016  # se expande al salir, no ahora
tap_at_exit 'rm -rf "$TMP"'
unset ORCA_TERMINAL_HANDLE BK_ACCOUNT BK_ACCOUNT_CLAUDE BK_ACCOUNT_CODEX CLAUDE_CONFIG_DIR CODEX_HOME BK_PROJECT \
      BK_WS_NAME BK_CHAT_PROVIDER WS_CHAT_CMD BK_ACCOUNTS_DIR BK_TASK_DIR
export HOME="$TMP/home" XDG_STATE_HOME="$TMP/state" XDG_CACHE_HOME="$TMP/cache" XDG_CONFIG_HOME="$TMP/config" \
       BK_FORCE=1 BK_BOT=0 PYTHONPYCACHEPREFIX="$TMP/pycache"
mkdir -p "$HOME" "$TMP/fake"
# shellcheck source=/dev/null
. "$HERE/orca_fake.sh"; orca_fake "$TMP/fake"
for b in claude agy cursor-agent open gh; do printf '#!/bin/sh\nexit 0\n' >"$TMP/fake/$b"; done
# codex falso: su --help ofrece --no-daemon, como Codex 0.172 (bk se la pasa solo si la ve, #85)
# shellcheck disable=SC2016  # $1 es del codex falso, no de este script
printf '#!/bin/sh\n[ "$1" = --help ] && echo "      --no-daemon"\nexit 0\n' >"$TMP/fake/codex"
chmod +x "$TMP/fake"/*
export PATH="$TMP/fake:$PATH"
out=""                                  # lo asigna tap_run

ACC="$XDG_STATE_HOME/bk/accounts"
tap_run out 0 python3 "$ROOT/lib/accounts.py" new codex cdx
tap_run out 0 python3 "$ROOT/lib/accounts.py" new claude trabajo
REPO="$TMP/proj"
tap_run out 0 git init -q -b main "$REPO"
tap_run out 0 git -C "$REPO" -c user.email=t@t -c user.name=t commit -q --allow-empty -m init
cd "$REPO"

# open_chat <proveedor> <args de bk chat…>: corre bk chat con ese proveedor (sin terminal: stdin de /dev/null, así no
# pregunta) y deja en $cmd lo que corre la terminal nueva y en $envs las variables con que arranca.
open_chat() {
  local p="$1" all; shift
  rm -f "$OR_FAKE/state.json"
  export BK_CHAT_PROVIDER="$p"           # vacío es lo mismo que sin definir: el de siempre
  tap_run out 0 "$ROOT/bin/bk" chat "$@" </dev/null
  all=$(orca_cmd)
  envs=${all#*&& env }; envs=${envs%% bash -c *}
  cmd=${all#* bash -c \'}; cmd=${cmd%\'}
}
cmd=""; envs=""

# --- #48: BK_CHAT_PROVIDER cambia el comando del chat del proyecto ---
while IFS='|' read -r prov want; do
  open_chat "$prov"
  [ "$cmd" = "$want" ]; tap_check $? "bk chat con BK_CHAT_PROVIDER abre ese proveedor" "$prov → $cmd"
done <<'EOF'
codex|codex --no-daemon
cursor|cursor-agent
agy|agy
cc|claude
claude|claude
EOF

# --- #47: bk chat --suelto abre el proveedor elegido ---
while IFS='|' read -r prov want; do
  open_chat "$prov" --suelto
  [ "$cmd" = "$want" ]; tap_check $? "bk chat --suelto abre el proveedor elegido" "$prov → $cmd"
done <<'EOF'
codex|codex --no-daemon
cursor|cursor-agent
agy|agy
cc|claude
EOF

# --- #47: con la cuenta del proveedor elegido, no la de claude ---
export BK_ACCOUNT_CODEX=cdx BK_ACCOUNT_CLAUDE=trabajo
open_chat codex --suelto
[[ "$envs" == *"'CODEX_HOME=$ACC/cdx'"* ]]
tap_check $? "bk chat --suelto con codex pasa la cuenta de codex" "$envs"
[[ "$envs" != *CLAUDE_CONFIG_DIR=* ]]
tap_check $? "bk chat --suelto con codex no pasa la cuenta de claude" "$envs"
open_chat "" --suelto
[ "$cmd" = claude ]; tap_check $? "bk chat --suelto sin proveedor sigue abriendo claude" "$cmd"
[[ "$envs" == *"'CLAUDE_CONFIG_DIR=$ACC/trabajo'"* ]]
tap_check $? "bk chat --suelto sin proveedor pasa la cuenta de claude" "$envs"
unset BK_ACCOUNT_CODEX BK_ACCOUNT_CLAUDE

# --- un nombre que no está en la lista no abre claude en su lugar: falla y lo dice ---
: >"$OR_FAKE/log"
export BK_CHAT_PROVIDER=gpt
tap_run out 1 "$ROOT/bin/bk" chat --suelto </dev/null
[[ "$out" == *"BK_CHAT_PROVIDER=gpt no es un proveedor del chat"* ]]
tap_check $? "BK_CHAT_PROVIDER desconocido falla y lo dice" "$out"
n=$(orca_creates)
[ "$n" = 0 ]
tap_check $? "BK_CHAT_PROVIDER desconocido no abre ningún chat" "abrió $n"

# --- quien le pasa a bk chat su comando (retomar una sesión: WS_CHAT_CMD) no lo pierde por BK_CHAT_PROVIDER ---
export WS_CHAT_CMD="claude --resume abc"
open_chat codex --suelto
[ "$cmd" = "claude --resume abc" ]; tap_check $? "BK_CHAT_PROVIDER no pisa el WS_CHAT_CMD de quien llama" "$cmd"
unset WS_CHAT_CMD

# --- bk chat --proveedor P: lo mismo sin la variable ---
while IFS='|' read -r args want; do
  # shellcheck disable=SC2086  # args son varias palabras a propósito
  open_chat "" $args
  [ "$cmd" = "$want" ]; tap_check $? "bk chat --proveedor abre ese proveedor" "$args → $cmd"
done <<'EOF2'
--proveedor codex|codex --no-daemon
--suelto --proveedor cursor|cursor-agent
--proveedor agy --suelto|agy
EOF2
: >"$OR_FAKE/log"
export BK_CHAT_PROVIDER=""
tap_run out 1 "$ROOT/bin/bk" chat --proveedor gpt </dev/null
[[ "$out" == *"gpt no es un proveedor del chat"* ]]
tap_check $? "bk chat --proveedor desconocido falla y lo dice" "$out"

# --- y el chat del proyecto, con la cuenta de ese proveedor ---
export BK_ACCOUNT_CODEX=cdx
open_chat codex
[[ "$envs" == *"'CODEX_HOME=$ACC/cdx'"* ]]
tap_check $? "bk chat con codex pasa la cuenta de ese proveedor" "$envs"
unset BK_ACCOUNT_CODEX

tap_done
