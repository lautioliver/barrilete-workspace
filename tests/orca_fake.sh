# shellcheck shell=bash
# El `orca` falso (tests/orca_fake.py) para los tests que lo necesitan. Se carga, no se corre:
#
#   . "$HERE/orca_fake.sh"; orca_fake "$TMP/fake"     # deja <carpeta>/orca (va primera en el PATH) y exporta OR_FAKE
#   orca_creates    cuántas terminales se pidieron
#   orca_last       el handle de la última que sigue abierta
#   orca_cmd        el comando con que se abrió (cd … && env … bash -c …)
#   orca_sent       lo que se escribió en las terminales: "<handle> <texto>", una línea por envío
orca_fake() {
  export OR_FAKE="$1/../orca-estado"
  mkdir -p "$1" "$OR_FAKE"; OR_FAKE=$(cd "$OR_FAKE" && pwd -P); : >"$OR_FAKE/log"
  printf '#!/bin/sh\nexec python3 "%s/orca_fake.py" "$@"\n' "$(cd "$(dirname "${BASH_SOURCE[0]}")" && pwd)" >"$1/orca"
  chmod +x "$1/orca"
  # ni la terminal de quien corre el test ni su registro
  unset ORCA_TERMINAL_HANDLE BK_ORCA BK_ORCA_REG
}
orca_creates() { awk '/^terminal create / {n++} END {print n + 0}' "$OR_FAKE/log"; }
orca_last() { jq -r '.terminals[-1].handle // empty' "$OR_FAKE/state.json"; }
orca_cmd() { jq -r '.terminals[-1].command // empty' "$OR_FAKE/state.json"; }
orca_sent() { sed -n 's/^terminal send --terminal \([^ ]*\) --text \(.*\) --enter --json$/\1 \2/p' "$OR_FAKE/log"; }
