#!/usr/bin/env bash
# shellcheck disable=SC2154  # tap_run asigna por nombre las variables que se leen después (out)
# bk insights summary|trend|breakdown|export|doctor (#127, ADR-004 del workspace): las consultas sobre el store.
# Todo va a HOME, CODEX_HOME y XDG_STATE_HOME temporales; el store de los casos numéricos se arma acá con eventos
# inventados (valores redondos, a mano), y el de las fixtures sale de tests/fixtures/insights/. Zona horaria fija.
set -u
HERE="$(cd "$(dirname "$0")" && pwd)"; ROOT="$(dirname "$HERE")"
TMP=$(cd "$(mktemp -d)" && pwd -P)
PIDS=()
cleanup() { for p in "${PIDS[@]:-}"; do [ -n "$p" ] && kill "$p" 2>/dev/null; done; rm -rf "$TMP"; }
# shellcheck disable=SC1091  # tap.sh se carga en tiempo de ejecución
. "$ROOT/scripts/agents/tap.sh"
tap_begin "tests/test_insights_query.sh"
tap_at_exit cleanup

unset TMUX TMUX_PANE BK_ACCOUNT BK_BACKEND BK_TASK_DIR CODEX_HOME
export BK_BACKEND=tmux   # su backend, no el de por defecto (lib/checks.sh corre con BK_TEST_STRICT=1, #150)
export PYTHONPYCACHEPREFIX="$TMP/pycache" TZ=America/Argentina/Buenos_Aires ROOT
INS="$ROOT/lib/insights.py"
FIX="$ROOT/tests/fixtures/insights"

# gen.py: el store de los casos numéricos. Zona horaria de los casos: UTC-3 (sin horario de verano).
#   m1 opus  sess-A proj1 2026-11-20T12:00Z (local 11-20 09:00)  in 1.000.000 out 100.000        => 6,00
#   m2 opus  sess-A proj1 2026-11-21T01:00Z (local 11-20 22:00)  in 500.000                      => 2,00
#   m3 sonnet sess-B proj2 2026-11-22T15:00Z                     in 1.000.000 out 1.000.000      => 12,00
#   r4 gpt-6.2-sol (sin tarifa) sess-C proj1 2026-11-24T12:00Z   in 200.000 out 50.000 cr 100.000 => N/D
#   m5 opus backfill sin sesión proj1 2026-11-10T12:00Z          in 100.000                      => 0,40
#   m6 modelo desconocido sess-B proj2 2026-11-22T16:00Z         in 1.000                        => N/D
#   m7 sonnet sess-B proj2 2026-11-25T12:00Z, con la tarifa de input nueva (3,00 desde 11-23)  in 1.000.000 => 3,00
# Vínculos: sess-A implementer (inferred), sess-B reviewer (inferred), sess-C unattributed (antes había uno inferred,
# reemplazado).
cat >"$TMP/gen.py" <<'PY'
import os, sys
sys.path.insert(0, os.path.join(os.environ["ROOT"], "lib"))
import insights_store as S
c = S.connect()
E = [
    ("claude:m1", "2026-11-20T12:00:00.000Z", "claude-transcript", "anthropic", "claude-opus-5-5", "claude-code", "sess-A", "proj1", 1000000, 100000, 0, 0, None, None, "reported"),
    ("claude:m2", "2026-11-21T01:00:00.000Z", "claude-transcript", "anthropic", "claude-opus-5-5", "claude-code", "sess-A", "proj1", 500000, 0, 0, 0, None, None, "reported"),
    ("claude:m3", "2026-11-22T15:00:00.000Z", "claude-transcript", "anthropic", "claude-sonnet-5-5", "claude-code", "sess-B", "proj2", 1000000, 1000000, 0, 0, None, None, "reported"),
    ("codex:r4", "2026-11-24T12:00:00.000Z", "codex-rollout", "openai", "gpt-6.2-sol", "codex", "sess-C", "proj1", 200000, 50000, 100000, 0, None, 10, "reported"),
    ("claude:m5", "2026-11-10T12:00:00.000Z", "stats-cache", "anthropic", "claude-opus-5-5", "claude-code", None, "proj1", 100000, 0, 0, 0, 0, None, "backfill"),
    ("claude:m6", "2026-11-22T16:00:00.000Z", "claude-transcript", "anthropic", None, "claude-code", "sess-B", "proj2", 1000, 0, 0, 0, None, None, "reported"),
    ("claude:m7", "2026-11-25T12:00:00.000Z", "claude-transcript", "anthropic", "claude-sonnet-5-5", "claude-code", "sess-B", "proj2", 1000000, 0, 0, 0, None, None, "reported"),
]
with c:
    for e in E:
        c.execute("INSERT INTO usage_events (event_id, occurred_at, source, provider, model, harness, session_id, project, input_tokens, output_tokens, cache_read_tokens, cache_write_tokens, cache_write_1h_tokens, reasoning_tokens, quality, raw_ref) VALUES (?,?,?,?,?,?,?,?,?,?,?,?,?,?,?,NULL)", e)
    c.execute("INSERT INTO model_prices (provider, model, category, usd_per_million, valid_from, source) VALUES ('anthropic','claude-sonnet-5-5','input',3.0,'2026-11-23','test')")
    L = [("sess-A", "proj1", "1-implementer", "implementer", 1, 5, "inferred", "task-window", "x", "2026-11-26T00:00:00Z", None),
         ("sess-B", "proj2", "2-reviewer", "reviewer", 2, 6, "inferred", "task-window", "x", "2026-11-26T00:00:00Z", None),
         ("sess-C", "proj1", "3-implementer", "implementer", 3, 7, "inferred", "branch", "x", "2026-11-25T00:00:00Z", "2026-11-26T00:00:00Z"),
         ("sess-C", "proj1", None, None, None, None, "unattributed", "none", "sin evidencia", "2026-11-26T00:00:00Z", None)]
    for l in L:
        c.execute("INSERT INTO attribution_links (session_id, project, task_id, role, issue, pr, level, method, evidence, ts, superseded_at) VALUES (?,?,?,?,?,?,?,?,?,?,?)", l)
    c.execute("INSERT INTO ingestion_sources (path, offset, size, errors, updated_at) VALUES ('/x/rota.jsonl', 10, 10, 2, '2026-11-26T00:00:00Z')")
    c.execute("INSERT INTO codex_reconciliation (path, session_id, status, events_tokens, reported_tokens, compaction_tokens, note, updated_at) VALUES ('/x/r.jsonl', 'cdx-x', 'mismatch', 5, 9, 0, 'input_tokens: 1 vs 2', '2026-11-26T00:00:00Z')")
PY
# big.py: 100.000 eventos de tres modelos en 60 días, con vínculos, para el tiempo de summary
cat >"$TMP/big.py" <<'PY'
import os, sys, random
sys.path.insert(0, os.path.join(os.environ["ROOT"], "lib"))
import insights_store as S
from datetime import datetime, timedelta, timezone
random.seed(7)
c = S.connect()
base = datetime(2026, 10, 1, tzinfo=timezone.utc)
models = ["claude-opus-5-5", "claude-sonnet-5-5", "claude-haiku-5-5", None]
rows = []
for i in range(100000):
    t = (base + timedelta(seconds=random.randrange(60 * 86400))).strftime("%Y-%m-%dT%H:%M:%S.000Z")
    rows.append((f"claude:b{i}", t, "claude-transcript", "anthropic", random.choice(models), "claude-code", f"s{i % 500}", f"p{i % 7}",
                 random.randrange(5000), random.randrange(2000), random.randrange(90000), random.randrange(3000), None, None, "reported", None))
with c:
    c.executemany("INSERT INTO usage_events VALUES (?,?,?,?,?,?,?,?,?,?,?,?,?,?,?,?)", rows)
    for s in range(500):
        c.execute("INSERT INTO attribution_links (session_id, project, task_id, role, issue, pr, level, method, evidence, ts) VALUES (?,?,?,?,?,?,?,?,?,?)",
                  (f"s{s}", "p0", f"t{s}", random.choice(["implementer", "reviewer"]), s, s, "inferred", "branch", "x", "2026-11-26T00:00:00Z"))
PY
# j.py: corre insights.py y muestra un valor del JSON que imprime. Un resultado que no es JSON da "nojson" (el caso lo compara y falla).
#   j.py .a.b[0].c -- args   un valor      j.py KEY:f1,f2 -- args   las filas de la lista KEY, "f1|f2" separadas por ";"      j.py len:KEY -- args
cat >"$TMP/j.py" <<'PY'
import json, os, re, subprocess, sys
i = sys.argv.index("--")
expr, args = sys.argv[1], sys.argv[i + 1:]
r = subprocess.run([sys.executable, os.path.join(os.environ["ROOT"], "lib", "insights.py")] + args, capture_output=True, text=True)
def fmt(x):
    if isinstance(x, float): return repr(round(x, 6))
    if isinstance(x, (dict, list)): return json.dumps(x, sort_keys=True)
    return str(x)
try:
    j = json.loads(r.stdout)
    if expr.startswith("."):
        for k in re.findall(r"[^.\[\]]+", expr):
            j = j[int(k)] if isinstance(j, list) else j[k]
        print(fmt(j))
    elif expr.startswith("len:"):
        print(len(j[expr[4:]]))
    else:
        key, fields = expr.split(":")
        print(";".join("|".join(fmt(row[f]) for f in fields.split(",")) for row in j[key]))
except Exception:
    print("nojson")
PY
# rc.py: el estado de salida y si avisó por stderr, sin que el caso espere un 1 o un 2 de un programa
cat >"$TMP/rc.py" <<'PY'
import os, subprocess, sys
r = subprocess.run([sys.executable, os.path.join(os.environ["ROOT"], "lib", "insights.py")] + sys.argv[1:], capture_output=True, text=True)
print(f"rc={r.returncode} stdout={'si' if r.stdout.strip() else 'no'} uso={'si' if 'uso' in r.stderr else 'no'}")
PY
# lk.py: summary --json con el lock de la ingesta tomado: no espera, avisa por stderr y consulta igual
cat >"$TMP/lk.py" <<'PY'
import json, os, subprocess, sys, time
t = time.time()
r = subprocess.run([sys.executable, os.path.join(os.environ["ROOT"], "lib", "insights.py"), "summary", "--json"], capture_output=True, text=True, timeout=30)
try:
    n = json.loads(r.stdout)["events"]
except Exception:
    n = "nojson"
print(f"events={n} warn={'1' if 'ingesta' in r.stderr else '0'} fast={'1' if time.time() - t < 5 else '0'}")
PY
cat >"$TMP/perf.py" <<'PY'
import json, os, subprocess, sys, time
t = time.time()
r = subprocess.run([sys.executable, os.path.join(os.environ["ROOT"], "lib", "insights.py"), "summary", "--json", "--no-ingest"], capture_output=True, text=True, timeout=60)
dt = time.time() - t
try:
    n = json.loads(r.stdout)["events"]
except Exception:
    n = "nojson"
print(f"events={n} fast={'1' if dt < 1.0 else '0'}")
PY
cat >"$TMP/hold.py" <<'PY'
import fcntl, os, sys, time
sys.path.insert(0, os.path.join(os.environ["ROOT"], "lib"))
import insights_store as S
d = S.insights_dir()
fd = os.open(os.path.join(d, "usage.lock"), os.O_CREAT | os.O_RDWR, 0o600)
fcntl.flock(fd, fcntl.LOCK_EX)
open(sys.argv[1], "w").write("held")
time.sleep(60)
PY
# cnt.py: los eventos que hay en el store (0 si todavía no existe)
cat >"$TMP/cnt.py" <<'PY'
import os, sqlite3
db = os.path.join(os.environ["XDG_STATE_HOME"], "bk", "insights", "usage.db")
try:
    print(sqlite3.connect(db).execute("select count(*) from usage_events").fetchone()[0])
except sqlite3.Error:
    print(0)
PY
# csvrows.py: filas de un CSV de export
cat >"$TMP/csvrows.py" <<'PY'
import csv, io, os, subprocess, sys
r = subprocess.run([sys.executable, os.path.join(os.environ["ROOT"], "lib", "insights.py")] + sys.argv[1:], capture_output=True, text=True)
rows = list(csv.reader(io.StringIO(r.stdout)))
print(f"{len(rows) - 1} {rows[0][0] if rows else 'vacio'}")
PY
# fork.py: un rollout bifurcado cuyo primer token_count arranca con el acumulado del padre
cat >"$TMP/fork.py" <<'PY'
import json, sys
def u(i, c, o): return {"input_tokens": i, "cached_input_tokens": c, "cache_write_input_tokens": 0, "output_tokens": o, "reasoning_output_tokens": 0, "total_tokens": i + o}
rows = [
    {"timestamp": "2026-11-23T10:00:00.000Z", "type": "session_meta", "payload": {"id": "cdx-fk", "session_id": "cdx-fk", "cwd": "/home/demo/proj", "model_provider": "openai", "forked_from_id": "cdx-0001", "parent_thread_id": "cdx-0001"}},
    {"timestamp": "2026-11-23T10:00:01.000Z", "type": "turn_context", "payload": {"turn_id": "turn-1", "model": "gpt-6.2-sol"}},
    {"timestamp": "2026-11-23T10:00:10.000Z", "ordinal": 1, "type": "token_usage_record", "payload": {"turn_id": "turn-1", "session_id": "cdx-fk", "response_id": "resp_fk1", "usage": u(1000, 0, 100)}},
    {"timestamp": "2026-11-23T10:00:10.100Z", "type": "event_msg", "payload": {"type": "token_count", "info": {"total_token_usage": u(9000, 0, 500), "last_token_usage": u(1000, 0, 100)}}},
]
open(sys.argv[1], "w").write("".join(json.dumps(r, separators=(",", ":")) + "\n" for r in rows))
PY
scen() { export HOME="$TMP/$1/home" XDG_STATE_HOME="$TMP/$1/state" CODEX_HOME="$TMP/$1/home/.codex"; mkdir -p "$HOME" "$XDG_STATE_HOME" "$CODEX_HOME"; }
J() { tap_run out 0 python3 "$TMP/j.py" "$@"; }

# ---- 1. summary ----
scen s1
tap_run out 0 python3 "$TMP/gen.py"
J .events -- summary --json --no-ingest
[ "$out" = "7" ]; tap_check $? "summary: cuenta los eventos del store" "got '$out'"
J .tokens -- summary --json --no-ingest
[ "$out" = '{"cache_read": 100000, "cache_write": 0, "input": 3801000, "output": 1150000, "total": 5051000}' ]; tap_check $? "summary: tokens por categoría y total (input sin la caché, decisión 7)" "got '$out'"
J .cost_usd -- summary --json --no-ingest
[ "$out" = "23.4" ]; tap_check $? "summary: costo ≈ API con el precio fechado de cada día (la tarifa nueva solo desde el 11-23)" "got '$out'"
J .cost_unpriced_tokens -- summary --json --no-ingest
[ "$out" = "351000" ]; tap_check $? "summary: los tokens sin tarifa (modelo sin precio y modelo desconocido) no suman 0 al costo: se cuentan aparte" "got '$out'"
J .unpriced_models -- summary --json --no-ingest
[ "$out" = '["(desconocido)", "gpt-6.2-sol"]' ]; tap_check $? "summary: el modelo desconocido y el que no tiene tarifa se nombran" "got '$out'"
J .coverage -- summary --json --no-ingest
[ "$out" = '{"attributed_pct": 91.1, "attributed_tokens": 4601000, "by_quality": {"backfill": 1, "derived": 0, "reported": 6}, "unattributed_tokens": 450000}' ]; tap_check $? "summary: cobertura de la atribución y de la calidad de los eventos" "got '$out'"
tap_run out 0 python3 "$INS" summary --no-ingest
r=0; printf '%s\n' "$out" | grep -q "sin tarifa" || r=1
tap_check $r "summary en texto: dice cuántos tokens quedaron sin tarifa"
r=0; printf '%s\n' "$out" | grep -q "cobertura" || r=1
tap_check $r "summary en texto: muestra la cobertura"

# ---- 2. filtros ----
J .events -- summary --json --no-ingest --since 2026-11-22
[ "$out" = "4" ]; tap_check $? "--since es un día local, inclusive" "got '$out'"
J .events -- summary --json --no-ingest --since 2026-11-21 --until 2026-11-21
[ "$out" = "0" ]; tap_check $? "--since/--until en hora local: lo del 21 a la 01:00 UTC es del 20 local" "got '$out'"
J .tokens.total -- summary --json --no-ingest --until 2026-11-20
[ "$out" = "1700000" ]; tap_check $? "--until incluye el día entero, también lo de 22:00 local" "got '$out'"
J .events -- summary --json --no-ingest --provider openai
[ "$out" = "1" ]; tap_check $? "--provider" "got '$out'"
J .events -- summary --json --no-ingest --model claude-opus-5-5
[ "$out" = "3" ]; tap_check $? "--model" "got '$out'"
J .events -- summary --json --no-ingest --project proj2
[ "$out" = "3" ]; tap_check $? "--project" "got '$out'"
J .events -- summary --json --no-ingest --role reviewer
[ "$out" = "3" ]; tap_check $? "--role sale del vínculo vigente" "got '$out'"
J .events -- summary --json --no-ingest --role implementer
[ "$out" = "2" ]; tap_check $? "--role: el vínculo reemplazado de sess-C no cuenta" "got '$out'"
J .tokens.total -- summary --json --no-ingest --role sin-atribuir
[ "$out" = "450000" ]; tap_check $? "--role sin-atribuir: el backfill y la sesión sin vínculo vigente" "got '$out'"
J .events -- summary --json --no-ingest --project proj1 --provider anthropic
[ "$out" = "3" ]; tap_check $? "los filtros se combinan" "got '$out'"

# ---- 3. trend ----
J 'rows:period,events,tokens,cost_usd,unpriced_tokens' -- trend --group-by day --json --no-ingest
[ "$out" = "2026-11-10|1|100000|0.4|0;2026-11-20|2|1600000|8.0|0;2026-11-22|2|2001000|12.0|1000;2026-11-24|1|350000|None|350000;2026-11-25|1|1000000|3.0|0" ]; tap_check $? "trend por día local: el día sin tarifa da N/D y los demás su costo" "got '$out'"
J 'rows:period,events,tokens,cost_usd,unpriced_tokens' -- trend --group-by week --json --no-ingest
[ "$out" = "2026-11-09|1|100000|0.4|0;2026-11-16|4|3601000|20.0|1000;2026-11-23|2|1350000|3.0|350000" ]; tap_check $? "trend por semana (lunes) en hora local" "got '$out'"

# ---- 4. breakdown ----
J rows:key,events,tokens,cost_usd,unpriced_tokens -- breakdown --by model --json --no-ingest
[ "$out" = "claude-sonnet-5-5|2|3000000|15.0|0;claude-opus-5-5|3|1700000|8.4|0;gpt-6.2-sol|1|350000|None|350000;(desconocido)|1|1000|None|1000" ]; tap_check $? "breakdown por modelo: ordenado por tokens, sin tarifa es N/D y el modelo nulo se ve como desconocido" "got '$out'"
J rows:key,events,tokens,cost_usd,unpriced_tokens -- breakdown --by provider --json --no-ingest
[ "$out" = "anthropic|6|4701000|23.4|1000;openai|1|350000|None|350000" ]; tap_check $? "breakdown por proveedor" "got '$out'"
J rows:key,events,tokens,cost_usd,unpriced_tokens -- breakdown --by role --json --no-ingest
[ "$out" = "reviewer|3|3001000|15.0|1000;implementer|2|1600000|8.0|0;(sin atribuir)|2|450000|0.4|350000" ]; tap_check $? "breakdown por rol: lo no atribuido se ve como tal" "got '$out'"
J rows:key,events,tokens -- breakdown --by project --json --no-ingest
[ "$out" = "proj2|3|3001000;proj1|4|2050000" ]; tap_check $? "breakdown por proyecto" "got '$out'"
J rows:key,events -- breakdown --by role --json --no-ingest --project proj1
[ "$out" = "implementer|2;(sin atribuir)|2" ]; tap_check $? "breakdown respeta los filtros" "got '$out'"
tap_run out 0 python3 "$INS" breakdown --by model --no-ingest
r=0; printf '%s\n' "$out" | grep -q "N/D" || r=1
tap_check $r "breakdown en texto: el modelo sin tarifa dice N/D, no 0"
tap_run out 0 python3 "$INS" breakdown --by role --no-ingest
r=0; printf '%s\n' "$out" | grep -q "(sin atribuir)" || r=1
tap_check $r "breakdown en texto: muestra (sin atribuir)"

# ---- 5. export ----
J len:events -- export --format json --no-ingest
[ "$out" = "7" ]; tap_check $? "export json: todos los eventos" "got '$out'"
J len:attribution_links -- export --format json --no-ingest
[ "$out" = "4" ]; tap_check $? "export json: los vínculos, con el historial de los reemplazados" "got '$out'"
J .events[0].event_id -- export --format json --no-ingest
[ "$out" = "claude:m5" ]; tap_check $? "export json: ordenado por instante" "got '$out'"
J .events[0].reasoning_tokens -- export --format json --no-ingest
[ "$out" = "None" ]; tap_check $? "export json: lo desconocido sale null, no 0" "got '$out'"
J .events[0].cache_write_1h_tokens -- export --format json --no-ingest
[ "$out" = "0" ]; tap_check $? "export json: trae todas las columnas del evento" "got '$out'"
J len:events -- export --format json --no-ingest --project proj2
[ "$out" = "3" ]; tap_check $? "export json respeta los filtros" "got '$out'"
tap_run out 0 python3 "$TMP/csvrows.py" export --format csv --no-ingest
[ "$out" = "7 event_id" ]; tap_check $? "export csv: una fila por evento, con encabezado" "got '$out'"
tap_run out 0 python3 "$TMP/csvrows.py" export --format csv --table links --no-ingest
[ "$out" = "4 id" ]; tap_check $? "export csv --table links: los vínculos" "got '$out'"

# ---- 6. doctor ----
mkdir -p "$HOME/.gemini/tmp/x/chats"; echo '{}' >"$HOME/.gemini/tmp/x/chats/s.json"
J sources:source,events -- doctor --json --no-ingest
[ "$out" = "claude-transcript|5;codex-rollout|1;stats-cache|1" ]; tap_check $? "doctor: cobertura por fuente" "got '$out'"
J harnesses:harness,in_use,events,status -- doctor --json --no-ingest
[ "$out" = "claude-code|False|6|ok;codex|False|1|ok;gemini|True|0|sin-ingesta" ]; tap_check $? "doctor: un harness en uso sin ingesta se señala" "got '$out'"
J source_errors:path,errors -- doctor --json --no-ingest
[ "$out" = "/x/rota.jsonl|2" ]; tap_check $? "doctor: errores de ingestion_sources" "got '$out'"
J codex_reconciliation:session_id,status,note -- doctor --json --no-ingest
[ "$out" = "cdx-x|mismatch|input_tokens: 1 vs 2" ]; tap_check $? "doctor: conciliaciones de Codex que no cierran" "got '$out'"
J unpriced_models:model,events,tokens -- doctor --json --no-ingest
[ "$out" = "gpt-6.2-sol|1|350000;(desconocido)|1|1000" ]; tap_check $? "doctor: modelos sin tarifa" "got '$out'"
J .sessions_without_link -- doctor --json --no-ingest
[ "$out" = "0" ]; tap_check $? "doctor: sesiones sin vínculo" "got '$out'"
J len:forks -- doctor --json --no-ingest
[ "$out" = "0" ]; tap_check $? "doctor: sin forks" "got '$out'"

# ---- 7. fixtures de los dos proveedores: la ingesta corre antes de consultar ----
scen s7
cp -R "$FIX/claude/projects" "$HOME/.claude-projects-src"
mkdir -p "$HOME/.claude"; mv "$HOME/.claude-projects-src" "$HOME/.claude/projects"
cp -R "$FIX/codex/sessions" "$CODEX_HOME/sessions"
J .events -- summary --json --no-ingest
[ "$out" = "0" ]; tap_check $? "--no-ingest: no ingiere, el store vacío da 0" "got '$out'"
J .events -- summary --json
tap_run n 0 python3 "$TMP/cnt.py"
[ "$out" = "$n" ]; tap_check $? "sin --no-ingest: la ingesta incremental corre antes de la consulta" "got '$out'"
r=0; [ "$n" -gt 9 ] || r=1
tap_check $r "las fixtures de Claude Code y de Codex entran juntas"
J .events -- summary --json --no-ingest --provider openai
[ "$out" = "9" ]; tap_check $? "fixtures: los 9 eventos de Codex" "got '$out'"
J .events -- summary --json --no-ingest --provider anthropic
[ "$out" = "$((n - 9))" ]; tap_check $? "fixtures: el resto es de Claude Code" "got '$out'"
J .tokens -- summary --json --no-ingest
first="$out"
J .tokens -- summary --json --no-ingest
[ "$out" = "$first" ]; tap_check $? "las consultas son reproducibles" "got '$out'"
J .coverage.attributed_tokens -- summary --json --no-ingest
[ "$out" = "0" ]; tap_check $? "sin atribuir (no corrió attribute): nada cuenta como atribuido" "got '$out'"
J .tokens.total -- summary --json --no-ingest
total="$out"
J .coverage.unattributed_tokens -- summary --json --no-ingest
[ "$out" = "$total" ]; tap_check $? "sin atribuir: toda la cobertura que falta se ve como no atribuida" "got '$out'"
J codex_reconciliation:session_id,status -- doctor --json --no-ingest
[ "$out" = "cdx-0003|reset" ]; tap_check $? "doctor sobre las fixtures: el reinicio del acumulado de cdx-0003" "got '$out'"
J len:forks -- doctor --json --no-ingest
[ "$out" = "0" ]; tap_check $? "doctor: el fork cdx-0002 arranca con su primera llamada y no se señala" "got '$out'"

# ---- 8. el fork con acumulado (decisión 9) ----
scen s8
mkdir -p "$CODEX_HOME/sessions/2026/11/23"
tap_run out 0 python3 "$TMP/fork.py" "$CODEX_HOME/sessions/2026/11/23/rollout-2026-11-23T10-00-00-cdx-fk.jsonl"
J forks:session_id,parent,first_total,first_call -- doctor --json
[ "$out" = "cdx-fk|cdx-0001|9500|1100" ]; tap_check $? "doctor: un fork que arranca con un acumulado mayor que su primera llamada" "got '$out'"

# ---- 9. lock tomado: avisa y consulta igual ----
scen s9
tap_run out 0 python3 "$TMP/gen.py"
python3 "$TMP/hold.py" "$TMP/held" &
PIDS+=($!)
for _ in 1 2 3 4 5 6 7 8 9 10 11 12 13 14 15 16 17 18 19 20 21 22 23 24 25 26 27 28 29 30; do [ -e "$TMP/held" ] || sleep 0.2; done
tap_run out 0 python3 "$TMP/lk.py"
[ "$out" = "events=7 warn=1 fast=1" ]; tap_check $? "con el lock de la ingesta tomado: avisa por stderr, no espera y consulta igual" "got '$out'"

# ---- 10. 100.000 eventos ----
scen s10
tap_run out 0 python3 "$TMP/big.py"
tap_run out 0 python3 "$TMP/perf.py"
[ "$out" = "events=100000 fast=1" ]; tap_check $? "100.000 eventos: summary en menos de 1 s" "got '$out'"

# ---- 11. uso ----
tap_run out 0 python3 "$TMP/rc.py" bogus
[ "$out" = "rc=2 stdout=no uso=si" ]; tap_check $? "un subcomando que no existe: uso y sale con 2" "got '$out'"
tap_run out 0 python3 "$TMP/rc.py" breakdown --no-ingest
[ "$out" = "rc=2 stdout=no uso=si" ]; tap_check $? "breakdown sin --by: uso y sale con 2" "got '$out'"
tap_run out 0 python3 "$TMP/rc.py" summary --since ayer --no-ingest
[ "$out" = "rc=2 stdout=no uso=si" ]; tap_check $? "una fecha que no es AAAA-MM-DD: uso y sale con 2" "got '$out'"
tap_run out 0 "$ROOT/bin/bk" --help
r=0; printf '%s\n' "$out" | grep -q "insights summary" || r=1
tap_check $r "la ayuda de bk cuenta bk insights summary"

# ---- 12. hallazgos de la autorevisión ----
scen s12
tap_run out 0 python3 "$TMP/gen.py"
J .cost_usd -- summary --json --no-ingest --provider openai
[ "$out" = "None" ]; tap_check $? "summary --json: si todo quedó sin tarifa el costo es null (N/D), no 0" "got '$out'"
J .events -- summary --json --no-ingest --role "(sin atribuir)"
[ "$out" = "2" ]; tap_check $? "--role acepta la etiqueta que imprime breakdown" "got '$out'"
tap_run out 0 python3 "$TMP/rc.py" summary --until 9999-12-31 --no-ingest
[ "$out" = "rc=2 stdout=no uso=si" ]; tap_check $? "una fecha fuera de rango: uso y sale con 2, sin traceback" "got '$out'"
tap_run out 0 python3 "$TMP/rc.py" summary --since 2026-12-01 --until 2026-11-01 --no-ingest
[ "$out" = "rc=2 stdout=no uso=si" ]; tap_check $? "--since posterior a --until: uso y sale con 2" "got '$out'"
tap_run out 0 python3 "$TMP/rc.py" trend --help
[ "$out" = "rc=0 stdout=si uso=no" ]; tap_check $? "--help después del subcomando muestra el uso" "got '$out'"
scen s13
mkdir -p "$CODEX_HOME/sessions/2026/11/23"
sed 1d "$TMP/s8/home/.codex/sessions/2026/11/23/rollout-2026-11-23T10-00-00-cdx-fk.jsonl" >"$CODEX_HOME/sessions/2026/11/23/rollout-2026-11-23T10-00-00-cdx-nometa.jsonl"
J len:forks -- doctor --json
[ "$out" = "0" ]; tap_check $? "doctor: un rollout sin session_meta no es un fork" "got '$out'"

# ---- 13. mutaciones que ningún caso atrapaba (cubren código que ya anda: pasan en su commit) ----
# ev.py <store|sin-fecha|doble-fuente>: eventos y fuentes extra sobre el store de gen.py (opus, tarifa 4,00 de input)
cat >"$TMP/ev.py" <<'PY'
import os, sys
sys.path.insert(0, os.path.join(os.environ["ROOT"], "lib"))
import insights_store as S
c = S.connect()
what = sys.argv[1]
def ev(eid, at, cw, cw1h, inp):
    c.execute("INSERT INTO usage_events (event_id, occurred_at, source, provider, model, harness, session_id, project, input_tokens, output_tokens, cache_read_tokens, cache_write_tokens, cache_write_1h_tokens, reasoning_tokens, quality, raw_ref) VALUES (?,?,?,?,?,?,?,?,?,?,?,?,?,?,?,NULL)",
              (eid, at, "claude-transcript", "anthropic", "claude-opus-5-5", "claude-code", "s", "p", inp, 0, 0, cw, cw1h, None, "reported"))
with c:
    if what == "fuente-sin-errores":
        c.execute("INSERT INTO ingestion_sources (path, offset, size, errors, updated_at) VALUES ('/x/sana.jsonl', 10, 10, 0, '2026-11-26T00:00:00Z')")
    elif what == "cache-1h":   # 1.000.000 de escritura de caché, 400.000 de ellos a 1 h: 600.000 x 5,00 + 400.000 x 8,00
        ev("claude:w1", "2026-11-20T12:00:00.000Z", 1000000, 400000, 0)
    elif what == "sin-fecha":
        ev("claude:n1", None, 0, 0, 1000000)
PY
scen s14
tap_run out 0 python3 "$TMP/gen.py"
tap_run out 0 python3 "$TMP/ev.py" fuente-sin-errores
J source_errors:path,errors -- doctor --json --no-ingest
[ "$out" = "/x/rota.jsonl|2" ]; tap_check $? "doctor: una fuente sin errores no aparece entre las de errores" "got '$out'"
J len:attribution_links -- export --format json --no-ingest --project proj2
[ "$out" = "1" ]; tap_check $? "export json con --project: solo los vínculos de las sesiones exportadas" "got '$out'"
J .attribution_links[0].session_id -- export --format json --no-ingest --project proj2
[ "$out" = "sess-B" ]; tap_check $? "export json con --project: el vínculo que queda es el de sess-B" "got '$out'"
scen s15
tap_run out 0 python3 "$TMP/ev.py" cache-1h
J .cost_usd -- summary --json --no-ingest
[ "$out" = "6.2" ]; tap_check $? "costo: la escritura de caché de 1 h se cobra a su tarifa y el resto a la de 5 min" "got '$out'"
scen s16
tap_run out 0 python3 "$TMP/ev.py" sin-fecha
J .cost_usd -- summary --json --no-ingest
[ "$out" = "None" ]; tap_check $? "costo: un evento sin fecha es N/D, no el precio de hoy" "got '$out'"

tap_done
