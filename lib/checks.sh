#!/usr/bin/env bash
# Los checks que corre bk land antes de que una rama entre a main. Sumá acá los tests que haya.
set -u
cd "$(dirname "$0")/.."
rc=0
for f in bin/bk lib/*.sh hooks/*.sh githooks/*; do [ -f "$f" ] && { bash -n "$f" || rc=1; }; done
# Ningún test le habla al Orca de verdad (abriría o cerraría terminales tuyas, #150): el `orca` que encuentran en el PATH
# es uno que falla y lo anota, y el test que lo llamó cuenta como fallido. Los que prueban Orca ponen el suyo
# (tests/orca_fake.py) primero en el PATH o en BK_ORCA. Tampoco heredan la terminal ni el registro de quien corre esto.
unset ORCA_TERMINAL_HANDLE BK_ORCA BK_ORCA_REG
GUARD=$(mktemp -d "${TMPDIR:-/tmp}/bk-checks-orca.XXXXXX") || exit 1
trap 'rm -rf "$GUARD"' EXIT
printf '#!/bin/sh\nprintf "orca %%s\\n" "$*" >>"%s/calls"\necho "orca: un test llamó al Orca real" >&2\nexit 97\n' "$GUARD" >"$GUARD/orca"
chmod +x "$GUARD/orca"
export PATH="$GUARD:$PATH"
export PYTHONPYCACHEPREFIX="${TMPDIR:-/tmp}/bk-checks-pycache"
for f in lib/*.py; do python3 -m py_compile "$f" || rc=1; done
# Un test que corre su función bk con env, command, exec, xargs o sh -c ejecuta el bk real (pasó el 2026-11-10)
python3 lib/check_test_fns.py tests/*.sh || rc=1
# Sin la terminal de quien corre los checks: un test que pregunta algo (el menú de bk chat) no se queda esperando
for t in tests/test_*.sh; do
  [ -f "$t" ] || continue
  rm -f "$GUARD/calls"
  bash "$t" </dev/null >/dev/null 2>&1 || { echo "falló $t"; rc=1; }
  [ ! -s "$GUARD/calls" ] || { echo "falló $t: llamó al Orca real ($(head -1 "$GUARD/calls"))"; rc=1; }
done
[ $rc -eq 0 ] && echo "checks ok"
exit $rc
