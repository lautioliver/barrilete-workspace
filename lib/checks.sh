#!/usr/bin/env bash
# Los checks que corre bk land antes de que una rama entre a main. Sumá acá los tests que haya.
set -u
cd "$(dirname "$0")/.."
rc=0
for f in bin/bk lib/*.sh hooks/*.sh githooks/*; do [ -f "$f" ] && { bash -n "$f" || rc=1; }; done
# Cada test fija su backend (BK_BACKEND, o ~/.config/bk/backend en su HOME): con BK_TEST_STRICT=1, bk y lib/agents.py
# salen con 3 si no hay ninguno, en vez de usar el de por defecto (que abriría o cerraría terminales de verdad, #150).
# Los que prueban Herdr lo piden ellos, con un herdr-app y un hc falsos.
# La config de tu HOME real (~/.config/bk/backend) tampoco cuenta: un test que no cambia HOME la heredaría.
# La terminal de quien corre los checks tampoco: el hook de estado la tomaría como pane (Herdr u Orca)
unset BK_BACKEND HC_TERMINAL_ID ORCA_TERMINAL_HANDLE
export BK_TEST_STRICT=1
export BK_TEST_REAL_HOME="$HOME"
export PYTHONPYCACHEPREFIX="${TMPDIR:-/tmp}/bk-checks-pycache"
for f in lib/*.py; do python3 -m py_compile "$f" || rc=1; done
# Un test que corre su función bk con env, command, exec, xargs o sh -c ejecuta el bk real (pasó el 2026-11-10)
python3 lib/check_test_fns.py tests/*.sh || rc=1
# Sin la terminal de quien corre los checks: un test que pregunta algo (el menú de bk chat) no se queda esperando
for t in tests/test_*.sh; do [ -f "$t" ] && { bash "$t" </dev/null >/dev/null 2>&1 || { echo "falló $t"; rc=1; }; }; done
[ $rc -eq 0 ] && echo "checks ok"
exit $rc
