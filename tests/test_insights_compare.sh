#!/usr/bin/env bash
# shellcheck disable=SC2154  # tap_run asigna por nombre las variables que se leen después (out, a, b)
# bk insights mark|marks|compare (#110, ADR-004 del workspace): marcas de cambios y comparación de períodos.
# Todo va a HOME, CODEX_HOME y XDG_STATE_HOME temporales, con un `gh` falso en el PATH (nunca la red ni el gh real). El store
# de los casos se arma con eventos inventados de valores redondos. Zona horaria fija (UTC-3).
#
# Escenario «big» (proyecto p, dos períodos de 14 días de 20 unidades cada uno):
#   antes  2026-11-01..11-14: los PRs 1..20 mergeados (issue 100+n), el PR n con 100.000·n tokens de entrada de opus (4 USD/M);
#          el PR 1000 cerrado sin merge del issue 101 (100.000 más: retrabajo, suma a su unidad); el PR 2001 mergeado del
#          issue 102 (100.000 de un modelo de tarifa propia, 10 USD/M: un issue con dos PRs suma los dos); una sesión sin
#          vínculo (100.000 de sonnet). Unidades: 20; PRs mergeados: 21; tokens 21.200.000; p50 1.000.000; p90 1.800.000.
#   después 11-15..11-28: los PRs 21..40, el PR n con 50.000·(n-20) tokens: p50 500.000, p90 900.000, total 10.500.000.
set -u
HERE="$(cd "$(dirname "$0")" && pwd)"; ROOT="$(dirname "$HERE")"
TMP=$(cd "$(mktemp -d)" && pwd -P)
cleanup() { rm -rf "$TMP"; }
# shellcheck disable=SC1091  # tap.sh se carga en tiempo de ejecución
. "$ROOT/scripts/agents/tap.sh"
tap_begin "tests/test_insights_compare.sh"
tap_at_exit cleanup

unset TMUX TMUX_PANE BK_ACCOUNT BK_BACKEND BK_TASK_DIR CODEX_HOME
export BK_BACKEND=tmux   # su backend, no el de por defecto (lib/checks.sh corre con BK_TEST_STRICT=1, #150)
export PYTHONPYCACHEPREFIX="$TMP/pycache" TZ=America/Argentina/Buenos_Aires ROOT TMP
INS="$ROOT/lib/insights.py"
NOTICE="Correlación, no causalidad: que dos períodos difieran no prueba que el cambio marcado lo causó. Este informe no saca conclusiones."

# gh falso: sin FAKE_GH_JSON falla; con él imprime ese archivo. Guarda los argumentos en FAKE_GH_LOG.
mkdir -p "$TMP/bin"
cat >"$TMP/bin/gh" <<'SH'
#!/bin/sh
echo "$*" >>"${FAKE_GH_LOG:-/dev/null}"
[ -f "${FAKE_GH_JSON:-/nonexistent}" ] || exit 1
cat "$FAKE_GH_JSON"
SH
chmod +x "$TMP/bin/gh"
export PATH="$TMP/bin:$PATH"

# gen.py MODO: big | short (el período «después» con 19 unidades) | tz (dos PRs a un lado y otro de la medianoche local)
cat >"$TMP/gen.py" <<'PY'
import os, sys
sys.path.insert(0, os.path.join(os.environ["ROOT"], "lib"))
import insights_store as S
mode = sys.argv[1]
c = S.connect()
def ev(eid, at, model, sess, proj, inp):
    c.execute("INSERT INTO usage_events (event_id, occurred_at, source, provider, model, harness, session_id, project, input_tokens, output_tokens, cache_read_tokens, cache_write_tokens, cache_write_1h_tokens, reasoning_tokens, quality, raw_ref) VALUES (?,?,?,?,?,?,?,?,?,?,?,?,?,?,?,NULL)",
              (eid, at, "claude-transcript", "anthropic", model, "claude-code", sess, proj, inp, 0, 0, 0, None, None, "reported"))
def link(sess, proj, issue, pr, role="implementer"):
    c.execute("INSERT INTO attribution_links (session_id, project, task_id, role, issue, pr, level, method, evidence, ts) VALUES (?,?,?,?,?,?,?,?,?,?)",
              (sess, proj, f"t-{sess}", role, issue, pr, "inferred", "task-window", "x", "2026-11-30T00:00:00Z"))
def pr(proj, n, issue, state, merged):
    c.execute("INSERT INTO pr_outcomes (project, pr, issue, state, merged_at, fetched_at) VALUES (?,?,?,?,?,?)", (proj, n, issue, state, merged, "2026-11-30T00:00:00Z"))
def day(base, k): return f"2026-11-{base + k:02d}"
with c:
    if mode in ("unpriced", "unpriced2"):
        # unpriced: 20 unidades con tarifa (0,4 USD·n) y 3 sin tarifa (modelo desconocido); unpriced2: 17 con tarifa y 3 sin
        priced = 20 if mode == "unpriced" else 17
        for n in range(1, priced + 1):
            pr("p", n, 100 + n, "merged", day(1, n % 14) + "T15:00:00.000Z")
            ev(f"e{n}", day(1, n % 14) + "T12:00:00.000Z", "claude-opus-5-5", f"s{n}", f"p#{n}", 100000 * n)
            link(f"s{n}", f"p#{n}", 100 + n, n)
        for k in range(3):
            n = 500 + k
            pr("p", n, 100 + n, "merged", "2026-11-04T15:00:00.000Z")
            ev(f"e{n}", "2026-11-04T12:00:00.000Z", "claude-sin-tarifa-1", f"s{n}", f"p#{n}", 100000)
            link(f"s{n}", f"p#{n}", 100 + n, n)
    elif mode == "twice":
        # un issue con dos PRs mergeados, uno en cada período: la unidad es del período de su último merge
        pr("p", 1, 101, "merged", "2026-11-03T15:00:00.000Z")
        pr("p", 2, 101, "merged", "2026-11-20T15:00:00.000Z")
        ev("e1", "2026-11-03T12:00:00.000Z", "claude-opus-5-5", "s1", "p#1", 100000)
        link("s1", "p#1", 101, 1)
    elif mode == "foreign":
        pr("p", 1, 101, "merged", "2026-11-03T15:00:00.000Z")
        pr("q", 2, 102, "merged", "2026-11-04T15:00:00.000Z")
    elif mode == "tz":
        for n, at in ((1, "2026-11-15T02:30:00.000Z"), (2, "2026-11-15T03:30:00.000Z")):
            pr("p", n, 100 + n, "merged", at)
            ev(f"e{n}", at[:11] + "01:00:00.000Z", "claude-opus-5-5", f"s{n}", "p", 100000)
            link(f"s{n}", "p", 100 + n, n)
    else:
        for cat in ("input", "output", "cache_read", "cache_write_5m", "cache_write_1h"):
            c.execute("INSERT INTO model_prices (provider, model, category, usd_per_million, valid_from, source) VALUES ('anthropic','claude-test-9',?,10.0,'2026-01-01','test')", (cat,))
        last = 40 if mode == "big" else 39
        for n in range(1, last + 1):
            before = n <= 20
            d = day(1, (n - 1) % 14) if before else day(15, (n - 21) % 14)
            pr("p", n, 100 + n, "merged", d + "T15:00:00.000Z")
            ev(f"e{n}", d + "T12:00:00.000Z", "claude-opus-5-5", f"s{n}", f"p#{n}", 100000 * n if before else 50000 * (n - 20))
            link(f"s{n}", f"p#{n}", 100 + n, n)
        pr("p", 1000, 101, "closed", None)
        ev("e1000", "2026-11-02T12:00:00.000Z", "claude-opus-5-5", "s1000", "p#1000", 100000)
        link("s1000", "p#1000", 101, 1000)
        pr("p", 2001, 102, "merged", "2026-11-03T15:00:00.000Z")
        ev("e2001", "2026-11-03T12:00:00.000Z", "claude-test-9", "s2001", "p#2001", 100000)
        link("s2001", "p#2001", 102, 2001)
        ev("eU", "2026-11-05T12:00:00.000Z", "claude-sonnet-5-5", "sU", "p#9", 100000)
PY
# jc.py EXPR -- args: corre insights.py y muestra un valor del JSON. «.a.b[0].c» un valor; «.a[*].k» los k separados por coma;
# «rc» el estado de salida y si hubo stdout/uso. Lo que no es JSON da "nojson" (el caso lo compara y falla).
cat >"$TMP/jc.py" <<'PY'
import json, os, re, subprocess, sys
i = sys.argv.index("--")
expr, args = sys.argv[1], ["x" * 2000 if a == "@NOTA-ENORME@" else a for a in sys.argv[i + 1:]]   # @NOTA-ENORME@: una nota de 2.000 caracteres
r = subprocess.run([sys.executable, os.path.join(os.environ["ROOT"], "lib", "insights.py")] + args, capture_output=True, text=True)
def fmt(x):
    if isinstance(x, float): return repr(round(x, 6))
    if isinstance(x, (dict, list)): return json.dumps(x, sort_keys=True)
    return str(x)
if expr.startswith("warn:"):
    print("si" if expr[5:] in r.stderr else "no")
    sys.exit(0)
if expr == "rc":
    print(f"rc={r.returncode} stdout={'si' if r.stdout.strip() else 'no'} uso={'si' if 'uso' in r.stderr else 'no'} traceback={'si' if 'Traceback' in r.stderr else 'no'}")
    sys.exit(0)
try:
    j = json.loads(r.stdout)
    keys = re.findall(r"[^.\[\]]+", expr)
    def walk(v, ks):
        if not ks: return [v]
        k, rest = ks[0], ks[1:]
        if k == "*": return [x for item in v for x in walk(item, rest)]
        return walk(v[int(k)] if isinstance(v, list) else v[k], rest)
    print(",".join(fmt(x) for x in walk(j, keys)))
except Exception:
    print("nojson")
PY
# txt.py -- args: el texto de una consulta (no JSON)
cat >"$TMP/txt.py" <<'PY'
import os, subprocess, sys
r = subprocess.run([sys.executable, os.path.join(os.environ["ROOT"], "lib", "insights.py")] + sys.argv[1:], capture_output=True, text=True)
print(r.stdout)
PY
# cat.py ARCHIVO: su contenido
cat >"$TMP/cat.py" <<'PY'
import sys
print(open(sys.argv[1]).read())
PY
# commit.py: un repo temporal con un commit fechado el 2026-11-12 (15:00 UTC), y `mark <sha>` corrido ahí sin --at
cat >"$TMP/commit.py" <<'PY'
import json, os, subprocess, sys, tempfile
d = tempfile.mkdtemp(dir=os.environ["TMP"])
env = dict(os.environ, GIT_AUTHOR_NAME="t", GIT_AUTHOR_EMAIL="t@t", GIT_COMMITTER_NAME="t", GIT_COMMITTER_EMAIL="t@t",
           GIT_AUTHOR_DATE="2026-11-12T15:00:00Z", GIT_COMMITTER_DATE="2026-11-12T15:00:00Z")
subprocess.run(["git", "init", "-q", d], check=True, env=env)
subprocess.run(["git", "-C", d, "commit", "-q", "--allow-empty", "-m", "x"], check=True, env=env)
sha = subprocess.run(["git", "-C", d, "rev-parse", "--short", "HEAD"], capture_output=True, text=True, check=True).stdout.strip()
r = subprocess.run([sys.executable, os.path.join(os.environ["ROOT"], "lib", "insights.py"), "mark", sha, "un commit", "--json"],
                   capture_output=True, text=True, cwd=d, env=env)
try:
    m = json.loads(r.stdout)["mark"]
    print(f"{m['kind']} {m['day']}")
except Exception:
    print("nojson")
PY
# dash.py: un repo temporal y `mark --kind commit -- --output=ARCHIVO nota` corrido ahí; el ARCHIVO ya existía con «x»
cat >"$TMP/dash.py" <<'PY'
import os, subprocess, sys, tempfile
d = tempfile.mkdtemp(dir=os.environ["TMP"])
env = dict(os.environ, GIT_AUTHOR_NAME="t", GIT_AUTHOR_EMAIL="t@t", GIT_COMMITTER_NAME="t", GIT_COMMITTER_EMAIL="t@t")
subprocess.run(["git", "init", "-q", d], check=True, env=env)
subprocess.run(["git", "-C", d, "commit", "-q", "--allow-empty", "-m", "x"], check=True, env=env)
f = os.path.join(d, "victima.txt")
open(f, "w").write("x")
r = subprocess.run([sys.executable, os.path.join(os.environ["ROOT"], "lib", "insights.py"), "mark", "--kind", "commit", "--no-ingest", "--", "--output=" + f, "nota"],
                   capture_output=True, text=True, cwd=d, env=env)
print(("intacto" if open(f).read() == "x" else "truncado") + f" rc={r.returncode}")
PY
scen() { export HOME="$TMP/$1/home" XDG_STATE_HOME="$TMP/$1/state" CODEX_HOME="$TMP/$1/home/.codex" FAKE_GH_LOG="$TMP/$1/gh.log"; unset FAKE_GH_JSON; mkdir -p "$HOME" "$XDG_STATE_HOME" "$CODEX_HOME"; : >"$FAKE_GH_LOG"; }
C() { tap_run out 0 python3 "$TMP/jc.py" "$@"; }
BA=(--before 2026-11-01..2026-11-14 --after 2026-11-15..2026-11-28)

# ---- 1. compare: n, p50/p90, cobertura y mezcla de cada período ----
scen big
tap_run out 0 python3 "$TMP/gen.py" big
C .before.n -- compare "${BA[@]}" --json --no-ingest
[ "$out" = "20" ]; tap_check $? "compare: n antes son las unidades mergeadas con tokens (un issue con dos PRs es una; el PR cerrado sin merge no es una)" "got '$out'"
C .after.n -- compare "${BA[@]}" --json --no-ingest
[ "$out" = "20" ]; tap_check $? "compare: n después" "got '$out'"
C .before.merged_prs -- compare "${BA[@]}" --json --no-ingest
[ "$out" = "21" ]; tap_check $? "compare: los PRs mergeados del período se cuentan aparte del n (21 PRs, 20 unidades)" "got '$out'"
C .before.tokens_total -- compare "${BA[@]}" --json --no-ingest
[ "$out" = "21200000" ]; tap_check $? "compare: los tokens de un issue suman todos sus PRs, también el PR cerrado sin merge (retrabajo) y el segundo PR mergeado" "got '$out'"
C .before.tokens_p50 -- compare "${BA[@]}" --json --no-ingest
[ "$out" = "1000000" ]; tap_check $? "compare: p50 de tokens por unidad antes (rango más cercano)" "got '$out'"
C .before.tokens_p90 -- compare "${BA[@]}" --json --no-ingest
[ "$out" = "1800000" ]; tap_check $? "compare: p90 de tokens por unidad antes" "got '$out'"
C .after.tokens_p50 -- compare "${BA[@]}" --json --no-ingest
[ "$out" = "500000" ]; tap_check $? "compare: p50 de tokens por unidad después" "got '$out'"
C .before.cost_usd_total -- compare "${BA[@]}" --json --no-ingest
[ "$out" = "85.4" ]; tap_check $? "compare: costo ≈ API con el precio fechado de cada modelo (un modelo con tarifa propia)" "got '$out'"
C .before.cost_usd_p50 -- compare "${BA[@]}" --json --no-ingest
[ "$out" = "4.0" ]; tap_check $? "compare: p50 del costo por unidad antes" "got '$out'"
C .before.cost_usd_p90 -- compare "${BA[@]}" --json --no-ingest
[ "$out" = "7.2" ]; tap_check $? "compare: p90 del costo por unidad antes" "got '$out'"
C .after.cost_usd_p50 -- compare "${BA[@]}" --json --no-ingest
[ "$out" = "2.0" ]; tap_check $? "compare: p50 del costo por unidad después" "got '$out'"
C .sufficient -- compare "${BA[@]}" --json --no-ingest
[ "$out" = "True" ]; tap_check $? "compare: con n ≥ 20 de los dos lados la muestra alcanza" "got '$out'"
C .change_pct -- compare "${BA[@]}" --json --no-ingest
[ "$out" = '{"cost_usd_p50": -50.0, "tokens_p50": -50.0}' ]; tap_check $? "compare: el cambio porcentual del p50 de tokens y de costo" "got '$out'"
C .before.coverage.attributed_pct -- compare "${BA[@]}" --json --no-ingest
[ "$out" = "99.5" ]; tap_check $? "compare: la cobertura del período (lo sin vínculo no se reparte)" "got '$out'"
C ".before.models[*].key" -- compare "${BA[@]}" --json --no-ingest
[ "$out" = "claude-opus-5-5,claude-sonnet-5-5,claude-test-9" ]; tap_check $? "compare: la mezcla de modelos del período, por tokens" "got '$out'"
C ".before.roles[*].key" -- compare "${BA[@]}" --json --no-ingest
[ "$out" = "implementer,(sin atribuir)" ]; tap_check $? "compare: la mezcla de roles del período, con lo no atribuido a la vista" "got '$out'"
C .notice -- compare "${BA[@]}" --json --no-ingest
[ "$out" = "$NOTICE" ]; tap_check $? "compare: el aviso fijo de correlación, no causalidad (json)" "got '$out'"
tap_run out 0 python3 "$TMP/txt.py" compare "${BA[@]}" --no-ingest
[[ "$out" == *"$NOTICE"* ]]; tap_check $? "compare: el aviso fijo de correlación, no causalidad (texto)" "got '$out'"
[[ "$out" == *"cambio p50"* ]]; tap_check $? "compare: el texto trae el cambio porcentual del p50 cuando la muestra alcanza" "got '$out'"
C .before.n -- compare "${BA[@]}" --project otro --json --no-ingest
[ "$out" = "0" ]; tap_check $? "compare: --project filtra los PRs del proyecto (el nombre de un worktree p#n cuenta como p)" "got '$out'"
C .before.n -- compare "${BA[@]}" --project p --json --no-ingest
[ "$out" = "20" ]; tap_check $? "compare: --project p incluye las sesiones de los worktrees p#n" "got '$out'"

# ---- 2. muestra insuficiente ----
scen short
tap_run out 0 python3 "$TMP/gen.py" short
C .after.n -- compare "${BA[@]}" --json --no-ingest
[ "$out" = "19" ]; tap_check $? "compare con 19: n después es 19" "got '$out'"
C .sufficient -- compare "${BA[@]}" --json --no-ingest
[ "$out" = "False" ]; tap_check $? "compare con n < 20 de un lado: la muestra no alcanza" "got '$out'"
C .change_pct -- compare "${BA[@]}" --json --no-ingest
[ "$out" = "None" ]; tap_check $? "compare con n < 20: no da un porcentaje" "got '$out'"
C .after.tokens_p50 -- compare "${BA[@]}" --json --no-ingest
[ "$out" = "None" ]; tap_check $? "compare con n < 20: el lado chico no da p50 (solo n y totales)" "got '$out'"
C .before.tokens_p50 -- compare "${BA[@]}" --json --no-ingest
[ "$out" = "1000000" ]; tap_check $? "compare con n < 20 de un lado: el otro lado, con n ≥ 20, sigue dando su p50" "got '$out'"
tap_run out 0 python3 "$TMP/txt.py" compare "${BA[@]}" --no-ingest
[[ "$out" == *"muestra insuficiente"* ]]; tap_check $? "compare con n < 20: el texto dice «muestra insuficiente»" "got '$out'"
[[ "$out" != *"cambio p50"* ]]; tap_check $? "compare con n < 20: el texto no trae el cambio porcentual" "got '$out'"
[[ "$out" == *"$NOTICE"* ]]; tap_check $? "compare con n < 20: el aviso de correlación, no causalidad sigue" "got '$out'"
C .before.tokens_total -- compare "${BA[@]}" --json --no-ingest
[ "$out" = "21200000" ]; tap_check $? "compare con n < 20: los totales se siguen mostrando" "got '$out'"

# ---- 2b. sin tarifa es N/D, nunca 0 (decisión de la persona); filtros y unidades con merges en los dos períodos ----
scen unp
tap_run out 0 python3 "$TMP/gen.py" unpriced
C .before.cost_usd_p50 -- compare "${BA[@]}" --json --no-ingest
[ "$out" = "4.0" ]; tap_check $? "compare con unidades sin tarifa: el p50 de costo sale solo de las que tienen tarifa (no cuenta un 0 por cada una)" "got '$out'"
C .before.cost_usd_p90 -- compare "${BA[@]}" --json --no-ingest
[ "$out" = "7.2" ]; tap_check $? "compare con unidades sin tarifa: el p90 de costo sale solo de las que tienen tarifa" "got '$out'"
C .before.cost_unpriced_units -- compare "${BA[@]}" --json --no-ingest
[ "$out" = "3" ]; tap_check $? "compare con unidades sin tarifa: dice cuántas quedaron fuera de los percentiles de costo" "got '$out'"
C .before.n -- compare "${BA[@]}" --json --no-ingest
[ "$out" = "23" ]; tap_check $? "compare con unidades sin tarifa: siguen contando en n y en los tokens" "got '$out'"
C .before.cost_usd_total_partial -- compare "${BA[@]}" --json --no-ingest
[ "$out" = "True" ]; tap_check $? "compare con unidades sin tarifa: el costo total se marca como parcial en el json" "got '$out'"
tap_run out 0 python3 "$TMP/txt.py" compare "${BA[@]}" --no-ingest
[[ "$out" == *"parcial"* ]]; tap_check $? "compare con unidades sin tarifa: el costo total se marca como parcial en la tabla" "got '$out'"
[[ "$out" == *"3 PRs con tokens sin tarifa"* ]]; tap_check $? "compare con unidades sin tarifa: el texto cuenta cuántas quedaron fuera" "got '$out'"
C .before.cost_usd_total_partial -- compare "${BA[@]}" --json --no-ingest --project otro
[ "$out" = "False" ]; tap_check $? "compare sin unidades sin tarifa: el costo total no es parcial" "got '$out'"
scen unp2
tap_run out 0 python3 "$TMP/gen.py" unpriced2
C .before.sufficient -- compare "${BA[@]}" --json --no-ingest
[ "$out" = "True" ]; tap_check $? "compare con 20 unidades de las que 3 sin tarifa: la muestra de tokens alcanza" "got '$out'"
C .before.cost_usd_p50 -- compare "${BA[@]}" --json --no-ingest
[ "$out" = "None" ]; tap_check $? "compare con menos de 20 unidades con tarifa: no hay p50 de costo (N/D), aunque los tokens alcancen" "got '$out'"
C .before.cost_usd_p90 -- compare "${BA[@]}" --json --no-ingest
[ "$out" = "None" ]; tap_check $? "compare con menos de 20 unidades con tarifa: no hay p90 de costo" "got '$out'"
C .before.tokens_p50 -- compare "${BA[@]}" --json --no-ingest
[ "$out" = "700000" ]; tap_check $? "compare con menos de 20 unidades con tarifa: el p50 de tokens sí sale (20 unidades)" "got '$out'"
tap_run out 0 python3 "$TMP/txt.py" compare "${BA[@]}" --no-ingest
[[ "$out" =~ costo\ p50\ por\ PR\ +N/D ]]; tap_check $? "compare: el costo sin tarifa suficiente se ve como N/D en la tabla" "got '$out'"
scen twice
tap_run out 0 python3 "$TMP/gen.py" twice
C .before.n -- compare "${BA[@]}" --json --no-ingest
[ "$out" = "0" ]; tap_check $? "compare: una unidad con PRs mergeados en los dos períodos no cuenta en el período del primer merge" "got '$out'"
C .after.n -- compare "${BA[@]}" --json --no-ingest
[ "$out" = "1" ]; tap_check $? "compare: una unidad con PRs mergeados en los dos períodos va al del último merge" "got '$out'"
C .before.merged_prs -- compare "${BA[@]}" --json --no-ingest
[ "$out" = "1" ]; tap_check $? "compare: los PRs mergeados se cuentan en su propio período aunque su unidad sea de otro" "got '$out'"
scen foreign
tap_run out 0 python3 "$TMP/gen.py" foreign
C .before.merged_prs -- compare "${BA[@]}" --json --no-ingest
[ "$out" = "2" ]; tap_check $? "compare sin --project: cuenta los PRs mergeados de todos los proyectos" "got '$out'"
C .before.merged_prs -- compare "${BA[@]}" --project p --json --no-ingest
[ "$out" = "1" ]; tap_check $? "compare --project p: los PRs mergeados de otro proyecto no cuentan" "got '$out'"

# ---- 2c. por qué no hay muestra, y períodos que no se pueden comparar ----
scen empty
C .hint -- compare "${BA[@]}" --json --no-ingest
[[ "$out" == *"--refresh"* ]]; tap_check $? "compare con pr_outcomes vacío: el json dice por qué y menciona --refresh" "got '$out'"
tap_run out 0 python3 "$TMP/txt.py" compare "${BA[@]}" --no-ingest
[[ "$out" == *"muestra insuficiente"* && "$out" == *"--refresh"* ]]; tap_check $? "compare con pr_outcomes vacío: el texto dice muestra insuficiente y menciona --refresh" "got '$out'"
scen big2
tap_run out 0 python3 "$TMP/gen.py" big
C .hint -- compare "${BA[@]}" --project otro --json --no-ingest
[[ "$out" == *"--project"* && "$out" == *"otro"* ]]; tap_check $? "compare con un --project que ningún PR tiene: el json dice por qué y menciona --project" "got '$out'"
tap_run out 0 python3 "$TMP/txt.py" compare "${BA[@]}" --project otro --no-ingest
[[ "$out" == *"ningún PR"* && "$out" == *"--project"* ]]; tap_check $? "compare con un --project que ningún PR tiene: el texto lo dice" "got '$out'"
C .hint -- compare "${BA[@]}" --json --no-ingest
[ "$out" = "None" ]; tap_check $? "compare con PRs del proyecto: no hay pista" "got '$out'"
C .warnings -- compare "${BA[@]}" --json --no-ingest
[ "$out" = "[]" ]; tap_check $? "compare con dos períodos del mismo largo y pasados: sin avisos" "got '$out'"
C .warnings -- compare --before 2026-11-01..2026-11-14 --after 2026-11-15..2026-11-18 --json --no-ingest
[[ "$out" == *"distinto largo"* ]]; tap_check $? "compare con períodos de distinto largo: avisa que los totales no son comparables" "got '$out'"
tap_run out 0 python3 "$TMP/txt.py" compare --before 2026-11-01..2026-11-14 --after 2026-11-15..2026-11-18 --no-ingest
[[ "$out" == *"distinto largo"* && "$out" == *"p50"* ]]; tap_check $? "compare con períodos de distinto largo: el texto avisa y dice que los p50 sí se comparan" "got '$out'"
C .warnings -- compare --before 2026-11-01..2026-11-14 --after 2999-01-01..2999-01-14 --json --no-ingest
[[ "$out" == *"futuro"* ]]; tap_check $? "compare con un «después» que llega al futuro: avisa que todavía no terminó" "got '$out'"

# ---- 2d. commit_day no toma un ref como opción de git ----
scen dash
tap_run out 0 python3 "$TMP/dash.py"
[ "$out" = "intacto rc=2" ]; tap_check $? "mark --kind commit con un ref que empieza con «-»: no se lo pasa a git como opción (no trunca un archivo) y pide --at" "got '$out'"

# ---- 3. días locales ----
scen tz
tap_run out 0 python3 "$TMP/gen.py" tz
C .before.merged_prs -- compare --before 2026-11-10..2026-11-14 --after 2026-11-15..2026-11-15 --json --no-ingest
[ "$out" = "1" ]; tap_check $? "compare: un PR mergeado a las 23:30 locales del 14 (02:30 UTC del 15) es del 14" "got '$out'"
C .after.merged_prs -- compare --before 2026-11-10..2026-11-14 --after 2026-11-15..2026-11-15 --json --no-ingest
[ "$out" = "1" ]; tap_check $? "compare: un PR mergeado a las 00:30 locales del 15 es del 15" "got '$out'"

# ---- 4. marcas (sobre el store «big» de arriba) ----
scen big
C .mark.kind -- mark abc1234 "primer cambio" --at 2026-11-15 --json
[ "$out" = "commit" ]; tap_check $? "mark: un hash hexadecimal es un commit" "got '$out'"
C .mark.day -- mark ADR-009 "ADR nuevo" --at 2026-11-20 --json
[ "$out" = "2026-11-20" ]; tap_check $? "mark --at fija el día de la marca" "got '$out'"
C ".marks[*].kind" -- marks --json
[ "$out" = "commit,adr" ]; tap_check $? "marks: la lista con su tipo (ADR-009 es un adr)" "got '$out'"
scen rem
C .mark.day -- mark ADR-011 "mal fechada" --at 2026-12-21 --json
C .mark.day -- mark ADR-011 "mal fechada" --at 2026-12-22 --json
[ "$out" = "2026-12-22" ]; tap_check $? "mark repetida con otro --at: corrige el día de la marca" "got '$out'"
C .created -- mark ADR-011 "mal fechada" --at 2026-12-23 --json
[ "$out" = "False" ]; tap_check $? "mark repetida con otro --at: no crea otra marca" "got '$out'"
C .updated -- mark ADR-011 "mal fechada" --at 2026-12-23 --json
[ "$out" = "False" ]; tap_check $? "mark repetida con el mismo día: no cuenta como actualizada" "got '$out'"
C .updated -- mark ADR-011 "mal fechada" --at 2026-12-24 --json
[ "$out" = "True" ]; tap_check $? "mark repetida con otro --at: dice que actualizó" "got '$out'"
C ".marks[*].day" -- marks --json
[ "$out" = "2026-12-24" ]; tap_check $? "marks: una sola marca, con el último día" "got '$out'"
scen big
C .mark.kind -- mark lessons/foo.md "una lección" --kind lesson --at 2026-11-18 --json
[ "$out" = "lesson" ]; tap_check $? "mark --kind lesson" "got '$out'"
C .created -- mark abc1234 "primer cambio" --at 2026-11-15 --json
[ "$out" = "False" ]; tap_check $? "mark es idempotente: la misma marca con su nota no se repite" "got '$out'"
C ".marks[*].ref" -- marks --json
[ "$out" = "abc1234,lessons/foo.md,ADR-009" ]; tap_check $? "marks: la repetida no agregó una fila; salen por día" "got '$out'"
C .mark.kind -- mark ADR-010 "sin consumo" --at 2026-12-20 --json
[ "$out" = "adr" ]; tap_check $? "mark ADR-010: un ADR en un día sin consumo" "got '$out'"
scen cm
tap_run out 0 python3 "$TMP/commit.py"
[ "$out" = "commit 2026-11-12" ]; tap_check $? "mark sin --at: un commit toma la fecha de su commit en la hora local" "got '$out'"
tap_run today 0 date +%F
scen hoy
C .mark.day -- mark "decisión sin fecha" "x" --json
[ "$out" = "$today" ]; tap_check $? "mark sin --at ni commit: es de hoy" "got '$out'"
scen dead
C rc -- mark deadbeef "un commit que git no conoce" --no-ingest
[ "$out" = "rc=2 stdout=no uso=si traceback=no" ]; tap_check $? "mark de un hash que git no conoce y sin --at: error de uso, no inventa la fecha de hoy" "got '$out'"
C .mark.day -- mark deadbeef "un commit que git no conoce" --at 2026-11-19 --json
[ "$out" = "2026-11-19" ]; tap_check $? "mark de un hash que git no conoce, con --at: se guarda con ese día" "got '$out'"
scen big
C rc -- mark "" "nota"
[ "$out" = "rc=2 stdout=no uso=si traceback=no" ]; tap_check $? "mark con ref vacía: error de uso" "got '$out'"
C rc -- mark abc1234 "   " --at 2026-11-15
[ "$out" = "rc=2 stdout=no uso=si traceback=no" ]; tap_check $? "mark con nota vacía: error de uso" "got '$out'"
C rc -- mark abc1234 "nota" --at 2026-13-45
[ "$out" = "rc=2 stdout=no uso=si traceback=no" ]; tap_check $? "mark con fecha inválida: error de uso" "got '$out'"
C rc -- mark abc1234 @NOTA-ENORME@ --at 2026-11-15
[ "$out" = "rc=2 stdout=no uso=si traceback=no" ]; tap_check $? "mark con una nota enorme: error de uso, no se guarda" "got '$out'"
C ".rows[*].marks[*].ref" -- trend --json --no-ingest --since 2026-11-15 --until 2026-11-15
[ "$out" = "abc1234" ]; tap_check $? "trend: la marca sale en el día de su serie" "got '$out'"
C ".rows[*].marks[*].ref" -- trend --group-by week --json --no-ingest --since 2026-11-13 --until 2026-11-15
[ "$out" = "abc1234" ]; tap_check $? "trend --group-by week: la marca del domingo 15 sale en la semana del lunes 9" "got '$out'"
C ".marks[*].ref" -- trend --json --no-ingest --since 2026-11-15 --until 2026-12-31
[ "$out" = "abc1234,lessons/foo.md,ADR-009,ADR-010" ]; tap_check $? "trend: las marcas del rango, por día" "got '$out'"
C ".marks[*].ref" -- trend --json --no-ingest --since 2026-12-10 --until 2026-12-31
[ "$out" = "ADR-010" ]; tap_check $? "trend: la marca de un día sin consumo sale igual en las marcas del rango" "got '$out'"
C ".rows[*].period" -- trend --json --no-ingest --since 2026-12-10 --until 2026-12-31
[ "$out" = "" ]; tap_check $? "trend: un día sin consumo no inventa una fila" "got '$out'"
tap_run out 0 python3 "$TMP/txt.py" trend --no-ingest --since 2026-11-15 --until 2026-11-15
[[ "$out" == *"primer cambio"* ]]; tap_check $? "trend en texto: muestra la nota de la marca" "got '$out'"
C ".marks[*].ref" -- trend --json --no-ingest --since 2026-11-19 --until 2026-11-30
[ "$out" = "ADR-009" ]; tap_check $? "trend: solo las marcas del rango pedido" "got '$out'"

# ---- 5. --around ----
C .change_pct -- compare --around abc1234 --json --no-ingest
[ "$out" = '{"cost_usd_p50": -50.0, "tokens_p50": -50.0}' ]; tap_check $? "compare --around <ref>: 14 días antes y 14 desde la marca, igual que los rangos a mano" "got '$out'"
C .mark.ref -- compare --around abc1234 --json --no-ingest
[ "$out" = "abc1234" ]; tap_check $? "compare --around: dice de qué marca sale" "got '$out'"
C .after.range -- compare --around 1 --json --no-ingest
[ "$out" = '{"from": "2026-11-15", "to": "2026-11-28"}' ]; tap_check $? "compare --around <id>: el día de la marca es del período «después»" "got '$out'"
C .before.range -- compare --around abc1234 --window 7 --json --no-ingest
[ "$out" = '{"from": "2026-11-08", "to": "2026-11-14"}' ]; tap_check $? "compare --around --window N: la ventana de cada lado" "got '$out'"
C rc -- compare --around no-existe --no-ingest
[ "$out" = "rc=2 stdout=no uso=si traceback=no" ]; tap_check $? "compare --around de una marca que no existe: error de uso" "got '$out'"
C rc -- compare --around abc1234 --before 2026-11-01..2026-11-14 --no-ingest
[ "$out" = "rc=2 stdout=no uso=si traceback=no" ]; tap_check $? "compare --around no se mezcla con --before" "got '$out'"
C rc -- compare --before 2026-11-01..2026-11-14 --no-ingest
[ "$out" = "rc=2 stdout=no uso=si traceback=no" ]; tap_check $? "compare --before sin --after: error de uso" "got '$out'"
C rc -- compare --around abc1234 --window 0 --no-ingest
[ "$out" = "rc=2 stdout=no uso=si traceback=no" ]; tap_check $? "compare --window 0: error de uso" "got '$out'"
C rc -- compare "${BA[@]}" --window 5 --no-ingest
[ "$out" = "rc=2 stdout=no uso=si traceback=no" ]; tap_check $? "compare --window sin --around: error de uso" "got '$out'"
C rc -- compare "${BA[@]}" --repo o/r --no-ingest
[ "$out" = "rc=0 stdout=si uso=no traceback=no" ]; tap_check $? "compare --repo sin --refresh: filtra por ese repo (como efficiency), no es un error" "got '$out'"
C rc -- compare --no-ingest
[ "$out" = "rc=2 stdout=no uso=si traceback=no" ]; tap_check $? "compare sin períodos: error de uso" "got '$out'"
C rc -- compare --before 2026-11-01..2026-11-20 --after 2026-11-10..2026-11-30 --no-ingest
[ "$out" = "rc=2 stdout=no uso=si traceback=no" ]; tap_check $? "compare con períodos que se solapan: error de uso" "got '$out'"
C rc -- compare --before 2026-11-15..2026-11-28 --after 2026-11-01..2026-11-14 --no-ingest
[ "$out" = "rc=2 stdout=no uso=si traceback=no" ]; tap_check $? "compare con el «después» anterior al «antes»: error de uso" "got '$out'"
C rc -- compare --before 2026-11-14..2026-11-01 --after 2026-11-15..2026-11-28 --no-ingest
[ "$out" = "rc=2 stdout=no uso=si traceback=no" ]; tap_check $? "compare con un rango al revés: error de uso" "got '$out'"
C rc -- compare --before 2026-11-01 --after 2026-11-15..2026-11-28 --no-ingest
[ "$out" = "rc=2 stdout=no uso=si traceback=no" ]; tap_check $? "compare con un rango sin «..»: error de uso" "got '$out'"
C rc -- compare --before 2026-11-01..2026-99-99 --after 2026-11-15..2026-11-28 --no-ingest
[ "$out" = "rc=2 stdout=no uso=si traceback=no" ]; tap_check $? "compare con una fecha inválida en el rango: error de uso" "got '$out'"
tap_run out 0 python3 "$INS" --help
[[ "$out" == *"compare"* ]]; tap_check $? "la ayuda de bk insights cuenta compare" "got '$out'"
[[ "$out" == *"mark"* ]]; tap_check $? "la ayuda de bk insights cuenta mark" "got '$out'"

# ---- 6. reproducible desde un export ----
tap_run out 0 python3 "$INS" export --format json --no-ingest
printf '%s' "$out" >"$TMP/export.json"
C ".marks[*].ref" -- export --format json --no-ingest
[ "$out" = "abc1234,ADR-009,lessons/foo.md,ADR-010" ]; tap_check $? "export json: trae las marcas" "got '$out'"
C ".pr_outcomes[0].pr" -- export --format json --no-ingest
[ "$out" = "1" ]; tap_check $? "export json: trae el desenlace de los PRs" "got '$out'"
C ".model_prices[*].model" -- export --format json --no-ingest
[[ "$out" == *claude-test-9* ]]; tap_check $? "export json: trae los precios, para que el costo se reproduzca" "got '$out'"
tap_run a 0 python3 "$TMP/jc.py" . -- compare "${BA[@]}" --json --no-ingest
scen fresh
tap_run b 0 python3 "$TMP/jc.py" . -- compare --from-export "$TMP/export.json" "${BA[@]}" --json
[ "$a" = "$b" ]; tap_check $? "compare --from-export da lo mismo que el store del que salió el export (con un store vacío)" "got '$b'"
[ ! -e "$XDG_STATE_HOME/bk/insights/usage.db" ]; tap_check $? "compare --from-export no crea ni toca el store" "store existe"
tap_run b 0 python3 "$TMP/jc.py" . -- compare --from-export "$TMP/export.json" --around abc1234 --json
[[ "$b" == *'"tokens_p50": -50.0'* ]]; tap_check $? "compare --from-export con --around usa las marcas del export" "got '$b'"
cat >"$TMP/price.py" <<'PY'
import json, os
d = json.load(open(os.path.join(os.environ["TMP"], "export.json")))
for r in d.get("model_prices", []):
    if r["model"] == "claude-opus-5-5" and r["category"] == "input":
        r["usd_per_million"] = 8.0
json.dump(d, open(os.path.join(os.environ["TMP"], "export2.json"), "w"))
PY
tap_run out 0 python3 "$TMP/price.py"
C .before.cost_usd_p50 -- compare --from-export "$TMP/export2.json" "${BA[@]}" --json
[ "$out" = "8.0" ]; tap_check $? "compare --from-export: el precio del export gana sobre la semilla del código" "got '$out'"
printf 'esto no es json' >"$TMP/malo.json"
C rc -- compare --from-export "$TMP/malo.json" "${BA[@]}"
[ "$out" = "rc=1 stdout=no uso=no traceback=no" ]; tap_check $? "compare --from-export de un archivo roto: un mensaje, no un traceback" "got '$out'"
C rc -- compare --from-export "$TMP/no-existe.json" "${BA[@]}"
[ "$out" = "rc=1 stdout=no uso=no traceback=no" ]; tap_check $? "compare --from-export de un archivo que no existe: un mensaje, no un traceback" "got '$out'"

# ---- 7. --refresh: el desenlace de los PRs sale de gh ----
scen gh
cat >"$TMP/prs.json" <<'JSON'
[{"number":7,"state":"MERGED","mergedAt":"2026-11-20T15:00:00Z","closingIssuesReferences":[{"number":70}]},
 {"number":8,"state":"CLOSED","mergedAt":null,"closingIssuesReferences":[]},
 {"number":9,"state":"OPEN","mergedAt":null,"closingIssuesReferences":[]}]
JSON
export FAKE_GH_JSON="$TMP/prs.json"
tap_run out 0 python3 "$TMP/jc.py" rc -- compare "${BA[@]}" --refresh --repo o/r --project p --json
[[ "$out" == "rc=0 "* ]]; tap_check $? "compare --refresh: trae los PRs de gh y consulta" "got '$out'"
C ".pr_outcomes[*].pr" -- export --format json --no-ingest
[ "$out" = "7,8,9" ]; tap_check $? "compare --refresh: guarda los PRs mergeados, los cerrados y los abiertos (efficiency muestra los abiertos)" "got '$out'"
C ".pr_outcomes[*].state" -- export --format json --no-ingest
[ "$out" = "merged,closed,open" ]; tap_check $? "compare --refresh: el estado de cada PR" "got '$out'"
C ".pr_outcomes[*].issue" -- export --format json --no-ingest
[ "$out" = "70,None,None" ]; tap_check $? "compare --refresh: el issue que cierra el PR; sin issue, null" "got '$out'"
C ".pr_outcomes[0].merged_at" -- export --format json --no-ingest
[ "$out" = "2026-11-20T15:00:00Z" ]; tap_check $? "compare --refresh: la fecha de merge" "got '$out'"
tap_run ghlog 0 python3 "$TMP/cat.py" "$FAKE_GH_LOG"
[[ "$ghlog" == *"--repo o/r"* ]]; tap_check $? "compare --refresh: pide los PRs del repo dado a gh" "got '$ghlog'"
tap_run out 0 python3 "$TMP/jc.py" rc -- compare "${BA[@]}" --refresh --repo o/r --project p --json
tap_run out 0 python3 "$TMP/jc.py" ".pr_outcomes[*].pr" -- export --format json --no-ingest
[ "$out" = "7,8,9" ]; tap_check $? "compare --refresh dos veces no duplica los PRs" "got '$out'"
rm -f "$FAKE_GH_JSON"
C rc -- compare "${BA[@]}" --refresh --repo o/r --project p --json --no-ingest
[ "$out" = "rc=0 stdout=si uso=no traceback=no" ]; tap_check $? "compare --refresh con gh caído: avisa y consulta con lo que hay" "got '$out'"
C warn:"no pude traer" -- compare "${BA[@]}" --refresh --repo o/r --project p --json --no-ingest
[ "$out" = "si" ]; tap_check $? "compare --refresh con gh caído: lo dice por stderr" "got '$out'"
C ".pr_outcomes[*].pr" -- export --format json --no-ingest
[ "$out" = "7,8,9" ]; tap_check $? "compare --refresh con gh caído: no borra lo que ya estaba" "got '$out'"
scen gh2
cat >"$TMP/many.py" <<'PY'
import json, os
json.dump([{"number": n, "state": "MERGED", "mergedAt": "2026-11-20T15:00:00Z", "closingIssuesReferences": []} for n in range(1, 1001)],
          open(os.path.join(os.environ["TMP"], "many.json"), "w"))
PY
tap_run out 0 python3 "$TMP/many.py"
export FAKE_GH_JSON="$TMP/many.json"
C warn:"límite de 1000" -- compare "${BA[@]}" --refresh --repo o/r --project p --json --no-ingest
[ "$out" = "si" ]; tap_check $? "compare --refresh: avisa si gh devolvió justo el límite de PRs (puede faltar historia)" "got '$out'"
rm -f "$FAKE_GH_JSON"
scen gh
C rc -- compare "${BA[@]}" --refresh --from-export "$TMP/export.json"
[ "$out" = "rc=2 stdout=no uso=si traceback=no" ]; tap_check $? "compare --refresh no se mezcla con --from-export" "got '$out'"

tap_done
