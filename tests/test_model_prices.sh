#!/usr/bin/env bash
# Precios fechados del costo «≈ API» (#108, ADR-004 del workspace): la tabla model_prices del store y cost() por fecha.
# Todo va a HOME y XDG_STATE_HOME temporales: nada toca ~/.claude, ~/.cache ni ~/.local/state reales.
set -u
HERE="$(cd "$(dirname "$0")" && pwd)"; ROOT="$(dirname "$HERE")"
TMP=$(cd "$(mktemp -d)" && pwd -P)
cleanup() { rm -rf "$TMP"; }
# shellcheck disable=SC1091  # tap.sh se carga en tiempo de ejecución
. "$ROOT/scripts/agents/tap.sh"
tap_begin "tests/test_model_prices.sh"
tap_at_exit cleanup
check_eq() { local r=0; [ "$1" = "$2" ] || r=1; tap_check "$r" "$3" "got '$1', want '$2'"; }   # el id es el tercero, literal

unset TMUX TMUX_PANE BK_ACCOUNT BK_BACKEND BK_TASK_DIR
export PYTHONPYCACHEPREFIX="$TMP/pycache" ROOT
export HOME="$TMP/home" XDG_STATE_HOME="$TMP/state"
mkdir -p "$HOME" "$XDG_STATE_HOME"
STORE="$ROOT/lib/insights_store.py"
out=""; want=""; n=""   # los llena tap_run

# p.py: consulta o cambia precios y calcula costos sin crashear (un error sale como "err:<Tipo>" y el caso lo compara)
cat >"$TMP/p.py" <<'PY'
import json, os, sqlite3, sys
sys.path.insert(0, os.path.join(os.environ["ROOT"], "lib"))
db = os.path.join(os.environ["XDG_STATE_HOME"], "bk", "insights", "usage.db")
U = {"in": 1_000_000, "out": 1_000_000, "cw5": 1_000_000, "cw1h": 1_000_000, "cr": 1_000_000}
def run(a):
    import usage
    if a[0] == "version":
        return str(sqlite3.connect(db).execute("select max(version) from schema_version").fetchone()[0])
    if a[0] == "tarifas":    # modelos distintos y filas del store
        c = sqlite3.connect(db)
        return "%d %d" % (c.execute("select count(distinct model) from model_prices").fetchone()[0],
                          c.execute("select count(*) from model_prices").fetchone()[0])
    if a[0] == "cols":
        return ",".join(sorted(r[1] for r in sqlite3.connect(db).execute("pragma table_info(model_prices)")))
    if a[0] == "sinfuente":
        return str(sqlite3.connect(db).execute("select count(*) from model_prices where source is null or source = '' or valid_from is null").fetchone()[0])
    if a[0] == "tarifa":     # tarifa <modelo> <tarifa> <usd> <valid_from>: una tarifa nueva, sin tocar lo anterior
        sqlite3.connect(db).execute("insert into model_prices (provider, model, category, usd_per_million, valid_from, source) values ('anthropic', ?, ?, ?, ?, 'test')", (a[1], a[2], float(a[3]), a[4])).connection.commit()
        return "ok"
    if a[0] == "cost":       # cost <modelo> [<día>]
        c = usage.cost(a[1], dict(U), a[2]) if len(a) > 2 else usage.cost(a[1], dict(U))
        return "None" if c is None else "%.4f" % c
    if a[0] == "nd":         # un modelo sin tarifa: el costo no es 0
        s = usage.summarize({"m1": ["gpt-sin-tarifa", "proj", 5, 5, 5, 5, 5]})
        return "%r %r" % (s["by_model"]["gpt-sin-tarifa"]["cost"], s["by_project"]["proj"]["cost"])
    if a[0] == "hubmoney":   # el hub manda el costo sin tarifa como null, no como 0.0
        import herdr_hub
        return "%r %r %r" % (herdr_hub.money(None), herdr_hub.money(1.234), herdr_hub.money(0.0))
    if a[0] == "statsnd":    # bk stats: un día y un proyecto solo con modelos sin tarifa son N/D (None), no $0.00
        import stats
        from datetime import date
        d = date.today().isoformat()
        s = stats.summary({"msgs": {"a": [d, "gpt-sin-tarifa", "proj", 5, 5, 5, 5, 5]}, "sessions": {}}, "proj")
        return "%r %r %r %r" % (s["per_day"][d]["cost"], s["today"]["cost"], s["project"]["cost"], s["cost"])
    if a[0] == "statsmix":   # un día con un modelo con tarifa y otro sin: suma lo que tiene tarifa
        import stats
        from datetime import date
        d = date.today().isoformat()
        s = stats.summary({"msgs": {"a": [d, "gpt-sin-tarifa", "proj", 5, 5, 5, 5, 5], "b": [d, "claude-opus-5-5", "proj", 1_000_000, 0, 0, 0, 0]}, "sessions": {}}, "proj")
        return "%.2f %.2f %.2f" % (s["per_day"][d]["cost"], s["today"]["cost"], s["project"]["cost"])
    if a[0] == "sinprices":
        return str(hasattr(usage, "PRICES"))
    if a[0] == "stats":      # costo de dos mensajes iguales, uno por día: stats.summary pone el precio de cada día
        import stats
        row = lambda d: [d, "claude-opus-5-5", "proj", 1_000_000, 0, 0, 0, 0]
        s = stats.summary({"msgs": {"a": row("2026-11-30"), "b": row("2026-12-01")}, "sessions": {}})
        return "%.2f %.2f" % (s["per_day"]["2026-11-30"]["cost"], s["per_day"]["2026-12-01"]["cost"])
    if a[0] == "metrics":    # metrics.parse_file con un mensaje por día
        import metrics
        def row(i, ts):
            return json.dumps({"type": "assistant", "sessionId": "s", "timestamp": ts, "cwd": "/x/proj", "message": {"id": i, "model": "claude-opus-5-5", "usage": {"input_tokens": 1_000_000, "output_tokens": 0}}})
        p = os.path.join(os.environ["HOME"], "m.jsonl")
        out = []
        for ts in ("2026-11-30T12:00:00.000Z", "2026-12-01T12:00:00.000Z"):
            open(p, "w").write(row("x", ts) + "\n")
            out.append("%.2f" % metrics.parse_file(p)["cost"])
        return " ".join(out)
    return "?"
try:
    print(run(sys.argv[1:]))
except Exception as e:
    print("err:", type(e).__name__)
PY
# El día de hoy en transcripts: opus-5-5, sonnet-5-5 y haiku-5-5 (un subagente); ayer queda afuera.
cat >"$TMP/mktoday.py" <<'PY'
import json, os
from datetime import datetime, time, timedelta, timezone
def iso(days_ago, h):
    t = datetime.combine(datetime.now().date() - timedelta(days=days_ago), time(h)).astimezone(timezone.utc)
    return t.strftime("%Y-%m-%dT%H:%M:%S.000Z")
def row(mid, model, ts, u, extra=None):
    e = {"type": "assistant", "sessionId": "sess-t", "timestamp": ts, "cwd": "/home/demo/proj",
         "message": {"id": mid, "model": model, "content": [{"type": "text", "text": "[omitido]"}], "usage": u}}
    e.update(extra or {})
    return json.dumps(e)
def u(i, o, cw, cw1h, cr):
    return {"input_tokens": i, "output_tokens": o, "cache_creation_input_tokens": cw, "cache_read_input_tokens": cr,
            "cache_creation": {"ephemeral_5m_input_tokens": cw - cw1h, "ephemeral_1h_input_tokens": cw1h}}
base = os.path.expanduser("~/.claude/projects/-home-demo-proj")
os.makedirs(base + "/sess-t/subagents", exist_ok=True)
open(base + "/sess-t.jsonl", "w").write("\n".join([
    row("t1", "claude-opus-5-5", iso(0, 12), u(2, 50, 100, 0, 1000)),
    row("t2", "claude-sonnet-5-5", iso(0, 13), u(7, 70, 900, 400, 5000)),
    row("t3", "claude-opus-5-5", iso(1, 12), u(9, 90, 0, 0, 9))]) + "\n")
open(base + "/sess-t/subagents/agent-x.jsonl", "w").write(
    row("t4", "claude-haiku-5-5", iso(0, 15), u(4, 80, 500, 0, 1000), extra={"isSidechain": True}) + "\n")
PY
# Lo mismo que el viejo PRICES: input, output, lectura de caché; escritura x1.25 (5m) y x2 (1h) del input.
cat >"$TMP/legacy.py" <<'PY'
P = {"claude-opus-5-5": (4.0, 20.0, 0.20), "claude-sonnet-5-5": (2.0, 10.0, 0.10), "claude-haiku-5-5": (0.10, 0.50, 0.01)}
R = [("claude-opus-5-5", 2, 50, 100, 0, 1000), ("claude-sonnet-5-5", 7, 70, 500, 400, 5000), ("claude-haiku-5-5", 4, 80, 500, 0, 1000)]
t = 0.0
for m, i, o, cw5, cw1h, cr in R:
    a, b, c = P[m]
    t += (i * a + o * b + cw5 * a * 1.25 + cw1h * a * 2 + cr * c) / 1e6
print("%.2f" % t)
PY

# ---- 1. la tabla en el store ----
tap_run out 0 python3 "$STORE" ingest
tap_run out 0 python3 "$TMP/p.py" version
check_eq "$out" "$(python3 -c 'import sys;sys.path.insert(0,sys.argv[1]);import insights_store as S;print(len(S.MIGRATIONS))' "$ROOT/lib")" "store: la migración de model_prices sube schema_version a la última"
tap_run out 0 python3 "$TMP/p.py" cols
check_eq "$out" "category,model,provider,source,usd_per_million,valid_from" "model_prices: proveedor, modelo, categoría, USD por millón, valid_from y fuente"
tap_run out 0 python3 "$TMP/p.py" tarifas
check_eq "$out" "12 60" "model_prices: la semilla trae los 12 modelos con sus 5 categorías"
tap_run out 0 python3 "$TMP/p.py" sinfuente
check_eq "$out" "0" "model_prices: ninguna tarifa sin fuente ni valid_from"

# ---- 2. cost() con la semilla da lo mismo que el viejo PRICES ----
tap_run out 0 python3 "$TMP/p.py" cost claude-opus-5-5 2026-11-30
check_eq "$out" "37.2000" "cost: la semilla de opus-5-5 suma 4 + 20 + 5 + 8 + 0.2"
tap_run out 0 python3 "$TMP/p.py" cost claude-haiku-5-5-20260101 2026-11-30
check_eq "$out" "$(python3 -c 'print("%.4f" % (0.10 + 0.50 + 0.125 + 0.20 + 0.01))')" "cost: un id con sufijo de fecha usa el prefijo más largo"
tap_run out 0 python3 "$TMP/p.py" sinprices
check_eq "$out" "False" "usage: PRICES ya no está en usage.py"

# ---- 3. cambiar una tarifa cambia el costo solo desde su valid_from ----
tap_run out 0 python3 "$TMP/p.py" tarifa claude-opus-5-5 input 6 2026-12-01
tap_run out 0 python3 "$TMP/p.py" cost claude-opus-5-5 2026-11-30
check_eq "$out" "37.2000" "tarifa nueva: el día anterior a su valid_from sigue costando lo de antes"
tap_run out 0 python3 "$TMP/p.py" cost claude-opus-5-5 2026-12-01
check_eq "$out" "39.2000" "tarifa nueva: desde su valid_from el input cuesta 6"
tap_run out 0 python3 "$TMP/p.py" stats
check_eq "$out" "4.00 6.00" "bk stats: el costo de cada día usa el precio de ese día"
tap_run out 0 python3 "$TMP/p.py" metrics
check_eq "$out" "4.00 6.00" "bk metrics: el costo de cada mensaje usa el precio de su día"
tap_run out 0 python3 "$STORE" ingest
tap_run out 0 python3 "$TMP/p.py" tarifas
check_eq "$out" "12 61" "tarifa nueva: la ingesta no pisa las tarifas ya cargadas"

# ---- 4. sin tarifa es N/D, nunca 0 ----
tap_run out 0 python3 "$TMP/p.py" cost gpt-sin-tarifa 2026-12-01
check_eq "$out" "None" "sin tarifa: cost() devuelve None"
tap_run out 0 python3 "$TMP/p.py" cost claude-opus-5-5 2000-01-01
check_eq "$out" "37.2000" "cost: un evento anterior a toda tarifa usa la semilla, que vale desde el principio"
tap_run out 0 python3 "$TMP/p.py" nd
check_eq "$out" "None None" "sin tarifa: el costo por modelo y por proyecto es N/D (None), no 0.0"

# ---- 5. los totales de hoy no cambian ----
rm -rf "$HOME/.cache" "$HOME/.claude"; rm -rf "$XDG_STATE_HOME/bk"
tap_run out 0 python3 "$TMP/mktoday.py"
tap_run out 0 python3 "$ROOT/lib/insights.py" ingest   # bk tokens --json lee del store y no ingiere (#129)
tap_run out 0 python3 "$ROOT/lib/usage.py" --json
cost_json=$(printf '%s' "$out" | python3 -c 'import json,sys;print("%.2f" % json.load(sys.stdin)["cost_usd"])')
tap_run want 0 python3 "$TMP/legacy.py"
check_eq "$cost_json" "$want" "hoy: cost_usd de bk tokens igual que con el viejo PRICES"

# ---- 5b. un proyecto sin tarifa no rompe a quienes suman el costo por proyecto ----
cat >"$TMP/side.py" <<'PY'
import json, os, sys
sys.path.insert(0, os.path.join(os.environ["ROOT"], "lib"))
base = os.path.expanduser("~/.claude/projects/-home-demo-nd")
os.makedirs(base, exist_ok=True)
from datetime import datetime, timezone
open(base + "/s.jsonl", "w").write(json.dumps({"type": "assistant", "timestamp": datetime.now(timezone.utc).strftime("%Y-%m-%dT%H:%M:%S.000Z"), "cwd": "/home/demo/nd", "message": {"id": "n1", "model": "gpt-sin-tarifa", "usage": {"input_tokens": 5, "output_tokens": 5}}}) + "\n")
import subprocess
subprocess.run([sys.executable, os.path.join(os.environ["ROOT"], "lib", "insights.py"), "ingest"], capture_output=True)   # el pie lee del store (#129)
try:
    import herdr_side
    r = herdr_side.usage("nd")
    print(r["here_tokens"], r["here_cost"])
except Exception as e:
    print("err:", type(e).__name__)
PY
tap_run out 0 python3 "$TMP/side.py"
r=0; [ "$out" = "10 None" ] || r=1; tap_check "$r" "sin tarifa: herdr_side.usage manda el costo del proyecto como null (N/D), no 0" "got '$out', want '10 None'"

# ---- 5c. N/D, nunca $0.00: el hub, bk stats y los mods de Herdr ----
tap_run out 0 python3 "$TMP/p.py" hubmoney
r=0; [ "$out" = "None 1.23 0.0" ] || r=1; tap_check "$r" "N/D: herdr_hub.money manda null sin tarifa, y 0.0 solo si el costo es de verdad 0" "got '$out', want 'None 1.23 0.0'"
tap_run out 0 python3 "$TMP/p.py" statsnd
r=0; [ "$out" = "None None None None" ] || r=1; tap_check "$r" "N/D: bk stats, un día y un proyecto solo con modelos sin tarifa son None" "got '$out', want 'None None None None'"
tap_run out 0 python3 "$TMP/p.py" statsmix
r=0; [ "$out" = "4.00 4.00 4.00" ] || r=1; tap_check "$r" "N/D: bk stats, un día con un modelo con tarifa suma lo que la tiene" "got '$out', want '4.00 4.00 4.00'"
tap_run out 0 python3 -c 'import re,sys;t=open(sys.argv[1]).read();print(sum(1 for m in re.finditer(r"toFixed\(2\)", t)))' "$ROOT/herdr/mods/lado/main.js"
tap_run want 0 python3 -c 'import sys;t=open(sys.argv[1]).read();print(t.count("N/D"))' "$ROOT/herdr/mods/lado/main.js"
case "$want" in 0) r=1 ;; *) r=0 ;; esac
tap_check "$r" "N/D: el mod lado muestra N/D cuando el costo es null" "N/D en lado/main.js: $want"
tap_run want 0 python3 -c 'import sys;t=open(sys.argv[1]).read();print(t.count("N/D"))' "$ROOT/herdr/mods/hub/stats.js"
case "$want" in 0) r=1 ;; *) r=0 ;; esac
tap_check "$r" "N/D: el hub (stats.js) muestra N/D cuando el costo es null" "N/D en hub/stats.js: $want"

# ---- 6. la etiqueta es siempre «≈ API» ----
tap_run out 0 python3 "$ROOT/lib/usage.py"
case "$out" in *"≈ API"*) r=0 ;; *) r=1 ;; esac
tap_check "$r" "etiqueta: bk tokens dice «≈ API»" "got '$out'"
tap_run n 0 python3 -c 'import glob,sys;print(sum(open(f).read().count("≈API") for f in glob.glob(sys.argv[1] + "/lib/*.py")))' "$ROOT"
check_eq "$n" "0" "etiqueta: ningún lib/*.py escribe «≈API» sin el espacio"
tap_run n 0 python3 -c 'import glob,sys;print(sum(open(f).read().count("equivalente en API") for f in glob.glob(sys.argv[1] + "/herdr/mods/*/*.js") + glob.glob(sys.argv[1] + "/lib/*.py")))' "$ROOT"
r=0; [ "$n" = "0" ] || r=1; tap_check "$r" "etiqueta: ni los mods de herdr/ ni lib/ dicen «costo equivalente en API» en vez de «≈ API»" "got '$n', want '0'"

tap_done
