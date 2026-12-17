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
# BK_STATE_DIR (bin/bk la exporta con el estado real de los agentes) tampoco: un test correría contra lo real (#167).
# BK_FROM, BK_CLIENT y BK_DRY son de la sesión o la orden de quien llama, no de los tests.
unset BK_BACKEND HC_TERMINAL_ID BK_STATE_DIR BK_FROM BK_CLIENT BK_DRY
export BK_TEST_STRICT=1
export BK_TEST_REAL_HOME="$HOME"
export PYTHONPYCACHEPREFIX="${TMPDIR:-/tmp}/bk-checks-pycache"
for f in lib/*.py; do python3 -m py_compile "$f" || rc=1; done
# Un test que corre su función bk con env, command, exec, xargs o sh -c ejecuta el bk real (pasó el 2026-11-10)
python3 lib/check_test_fns.py tests/*.sh || rc=1
# Sin la terminal de quien corre los checks: un test que pregunta algo (el menú de bk chat) no se queda esperando
# La salida de cada test va a un archivo; si el test falla se queda y se dice dónde, si pasa se borra (#167).
logs=$(mktemp -d "${TMPDIR:-/tmp}/bk-checks-logs.XXXXXX")
for t in tests/test_*.sh; do
  [ -f "$t" ] || continue
  log="$logs/$(basename "$t" .sh).log"
  if bash "$t" </dev/null >"$log" 2>&1; then rm -f "$log"; else echo "falló $t, salida en $log"; rc=1; fi
done
rmdir "$logs" 2>/dev/null
[ $rc -eq 0 ] && echo "checks ok"
exit $rc
