#!/usr/bin/env bash
# shellcheck disable=SC2154,SC2319  # tap_run asigna por nombre las variables que se leen después (out); tap_check $? sigue a un [ a propósito (AGENTS.md)
# bk tokens y bk stats leen del store de Insights (#129, decisión 1 del ADR-004): los mismos números que antes,
# la ingesta antes de la consulta de una persona y no en el pie, y las cachés propias que siguen escribiéndose
# (las lee herdr_hub.py hasta #111). Todo va a HOME y XDG_STATE_HOME temporales; zona horaria fija.
set -u
HERE="$(cd "$(dirname "$0")" && pwd)"; ROOT="$(dirname "$HERE")"
TMP=$(cd "$(mktemp -d)" && pwd -P)
cleanup() { rm -rf "$TMP"; }
# shellcheck disable=SC1091  # tap.sh se carga en tiempo de ejecución
. "$ROOT/scripts/agents/tap.sh"
tap_begin "tests/test_insights_readers.sh"
tap_at_exit cleanup

unset TMUX TMUX_PANE BK_ACCOUNT BK_BACKEND BK_TASK_DIR BK_PROJECT CODEX_HOME
export PYTHONPYCACHEPREFIX="$TMP/pycache" TZ=America/Argentina/Buenos_Aires ROOT

scen() { export HOME="$TMP/$1/home" XDG_STATE_HOME="$TMP/$1/state"; mkdir -p "$HOME" "$XDG_STATE_HOME"; }

# tr.py: transcripts de Claude Code con fechas de hoy (mediodía local) y de ayer, en HOME.
#   m1 opus   proj pjA  in 1000 out 200 cw 300 (1h 100) cr 5000 — dos líneas del mismo id (la de más output es la final)
#   m2 sonnet proj pjB  in 500 out 50 cr 100
#   m3 modelo sin tarifa pjB  in 40 out 10
#   m4 <synthetic> (no cuenta)
#   m5 opus ayer pjA in 2000 out 100
#   m6 haiku, en un subagente (isSidechain) de la misma sesión, pjA  in 70 out 7 cr 700
cat >"$TMP/tr.py" <<'PY'
import json, os
from datetime import datetime, timedelta
home = os.environ["HOME"]
d = os.path.join(home, ".claude", "projects", "-tmp-pjA")
os.makedirs(os.path.join(d, "s1", "subagents"), exist_ok=True)
noon = datetime.now().replace(hour=12, minute=0, second=0, microsecond=0).astimezone()
def ts(base, m): return (base + timedelta(minutes=m)).astimezone().astimezone(__import__("datetime").timezone.utc).strftime("%Y-%m-%dT%H:%M:%S.000Z")
def line(mid, model, base, m, cwd, i=0, o=0, cw=0, cw1h=0, cr=0, side=False, sid="s1"):
    u = {"input_tokens": i, "output_tokens": o, "cache_creation_input_tokens": cw, "cache_read_input_tokens": cr,
         "cache_creation": {"ephemeral_1h_input_tokens": cw1h}}
    return json.dumps({"type": "assistant", "sessionId": sid, "timestamp": ts(base, m), "cwd": cwd, "isSidechain": side,
                       "message": {"id": mid, "model": model, "usage": u}})
user = lambda base, m, sid="s1": json.dumps({"type": "user", "sessionId": sid, "timestamp": ts(base, m), "message": {"content": "hola"}})
y = noon - timedelta(days=1)
main = [user(noon, 0), line("m1", "claude-opus-5-5", noon, 1, "/tmp/pjA", 1000, 50, 300, 100, 5000),
        line("m1", "claude-opus-5-5", noon, 1, "/tmp/pjA", 1000, 200, 300, 100, 5000),
        line("m2", "claude-sonnet-5-5", noon, 2, "/tmp/pjB", 500, 50, 0, 0, 100),
        line("m3", "claude-zzz-9", noon, 3, "/tmp/pjB", 40, 10), line("m4", "<synthetic>", noon, 4, "/tmp/pjB", 9, 9),
        user(y, 0), line("m5", "claude-opus-5-5", y, 1, "/tmp/pjA", 2000, 100)]
open(os.path.join(d, "s1.jsonl"), "w").write("\n".join(main) + "\n")
open(os.path.join(d, "s1", "subagents", "agent-1.jsonl"), "w").write(
    line("m6", "claude-haiku-5-5", noon, 5, "/tmp/pjA", 70, 7, 0, 0, 700, side=True) + "\n")
PY
# st.py: eventos de hoy y de ayer directo en el store, SIN transcripts: lo que sale tiene que venir del store.
#   e1 opus pjA hoy in 1.000.000 out 100.000 cw 200.000 (1h 0) cr 3.000.000 sess-X
#   e2 sonnet pjB hoy in 500.000 sess-Y
#   e3 opus pjA ayer 13:00 in 100.000 sess-X (la sesión dura 23 h)
#   e4 codex hoy (no es de Claude Code: no entra en bk tokens ni bk stats)
cat >"$TMP/st.py" <<'PY'
import os, sys
sys.path.insert(0, os.path.join(os.environ["ROOT"], "lib"))
import insights_store as S
from datetime import datetime, timedelta, timezone
noon = datetime.now().replace(hour=12, minute=0, second=0, microsecond=0).astimezone()
iso = lambda t: t.astimezone(timezone.utc).strftime("%Y-%m-%dT%H:%M:%S.000Z")
c = S.connect()
rows = [("claude:e1", iso(noon), "anthropic", "claude-opus-5-5", "claude-code", "sess-X", "pjA", 1000000, 100000, 3000000, 200000, 0, "reported"),
        ("claude:e2", iso(noon + timedelta(minutes=1)), "anthropic", "claude-sonnet-5-5", "claude-code", "sess-Y", "pjB", 500000, 0, 0, 0, 0, "reported"),
        ("claude:e3", iso(noon - timedelta(days=1, hours=-1)), "anthropic", "claude-opus-5-5", "claude-code", "sess-X", "pjA", 100000, 0, 0, 0, 0, "reported"),
        ("codex:e4", iso(noon), "openai", "gpt-6.2-sol", "codex", "sess-Z", "pjA", 999999, 1, 0, 0, 0, "reported")]
with c:
    for r in rows:
        c.execute("INSERT INTO usage_events (event_id, occurred_at, source, provider, model, harness, session_id, project, input_tokens, output_tokens, cache_read_tokens, cache_write_tokens, cache_write_1h_tokens, quality) "
                  "VALUES (?,?,'test',?,?,?,?,?,?,?,?,?,?,?)", r)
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
# j.py: corre un script de lib/ y muestra campos de su JSON. j.py <script> <expr> -- args   (expr: .a.b o a,b = campos de arriba)
cat >"$TMP/j.py" <<'PY'
import json, os, re, subprocess, sys
i = sys.argv.index("--")
script, expr, args = sys.argv[1], sys.argv[2], sys.argv[i + 1:]
r = subprocess.run([sys.executable, os.path.join(os.environ["ROOT"], "lib", script)] + args, capture_output=True, text=True)
def fmt(x):
    if isinstance(x, float): return repr(round(x, 6))
    return json.dumps(x, sort_keys=True) if isinstance(x, (dict, list)) else str(x)
try:
    j = json.loads(r.stdout)
    out = []
    for e in expr.split(","):
        v = j
        for k in re.findall(r"[^.\[\]]+", e):
            v = v[int(k)] if isinstance(v, list) else v[k]
        out.append(fmt(v))
    print("|".join(out))
except Exception:
    print("nojson")
PY
# err.py: corre un script de lib/ y muestra si su stderr dice que la ingesta falló (fallo|ok) y su estado
cat >"$TMP/err.py" <<'PY'
import os, subprocess, sys
r = subprocess.run([sys.executable, os.path.join(os.environ["ROOT"], "lib", sys.argv[1])] + sys.argv[2:], capture_output=True, text=True)
print(("fallo" if "la ingesta falló" in r.stderr else "ok") + "|" + str(r.returncode) + "|" + r.stderr.strip()[:200])
PY
# legacy.py: lo que daban antes del cambio las funciones que leen los transcripts (siguen en el código: las usa el hub).
#   usage: summarize(scan) de hoy · stats: summary(scan) completo. Imprime el JSON de lo que bk usaría.
cat >"$TMP/legacy.py" <<'PY'
import json, os, sys
from datetime import datetime
sys.path.insert(0, os.path.join(os.environ["ROOT"], "lib"))
if sys.argv[1] == "usage":
    import usage as U
    now = datetime.now()
    st = {"offsets": {}, "msgs": {}}
    U.scan(st, now.replace(hour=0, minute=0, second=0, microsecond=0).timestamp())
    print(json.dumps(U.summarize(st["msgs"]), sort_keys=True))
else:
    import stats as ST
    st = ST.scan({"offsets": {}, "msgs": {}, "sessions": {}})
    s = ST.summary(st)
    s.pop("per_day"); s.pop("sessions"); s.pop("longest_session")
    print(json.dumps(s, sort_keys=True, default=str))
PY
# same.py: lo que da el lector nuevo (--json) sacando lo que depende de la hora: debe ser igual al legacy
cat >"$TMP/same.py" <<'PY'
import json, os, subprocess, sys
script = {"usage": "usage.py", "stats": "stats.py"}[sys.argv[1]]
new = json.loads(subprocess.run([sys.executable, os.path.join(os.environ["ROOT"], "lib", script), "--json"], capture_output=True, text=True).stdout)
old = json.loads(subprocess.run([sys.executable, sys.argv[2], sys.argv[1]], capture_output=True, text=True).stdout)
if sys.argv[1] == "stats":
    new.pop("sessions"); new.pop("longest_session")
print("igual" if new == old else "distinto\nnuevo=%s\nviejo=%s" % (json.dumps(new, sort_keys=True), json.dumps(old, sort_keys=True)))
PY
J() { tap_run out 0 python3 "$TMP/j.py" "$@"; }
TODAY=$(date +%Y-%m-%d)

# ---- bk tokens: del store ----
scen t1
tap_run out 0 python3 "$TMP/st.py"
J usage.py tokens,messages,breakdown -- --json
[ "$out" = '1800000|2|{"cr": 3000000, "cw1h": 0, "cw5": 200000, "in": 1500000, "out": 100000}' ]; tap_check $? "bk tokens --json: los tokens del día salen del store, sin las lecturas de caché y sin lo de Codex" "got '$out'"
J usage.py by_project -- --json
[ "$out" = '{"pjA": {"cost": 7.6, "msgs": 1, "tokens": 1300000}, "pjB": {"cost": 1.0, "msgs": 1, "tokens": 500000}}' ]; tap_check $? "bk tokens --json: por proyecto desde el store" "got '$out'"
J usage.py by_model,cost_usd -- --json
[ "$out" = '{"claude-opus-5-5": {"cost": 7.6, "msgs": 1, "tokens": 1300000}, "claude-sonnet-5-5": {"cost": 1.0, "msgs": 1, "tokens": 500000}}|8.6' ]; tap_check $? "bk tokens --json: por modelo y costo ≈ API desde el store" "got '$out'"
tap_run out 0 python3 "$ROOT/lib/usage.py"
r=0; printf '%s\n' "$out" | grep -q "1.8M tokens" || r=1
tap_check $r "bk tokens: la tabla de una persona también sale del store"

# ---- bk tokens: la ingesta ----
scen t2
tap_run out 0 python3 "$TMP/tr.py"
tap_run out 0 python3 "$ROOT/lib/usage.py"
tap_run out 0 python3 "$TMP/cnt.py"
[ "$out" = "5" ]; tap_check $? "bk tokens (una persona) ingiere los transcripts antes de leer el store" "got '$out'"
r=0; [ -f "$HOME/.cache/barrilete/usage-$TODAY.json" ] || r=1
tap_check $r "bk tokens sigue escribiendo usage-<fecha>.json (lo lee herdr_hub.py hasta #111)"
scen t3
tap_run out 0 python3 "$TMP/tr.py"
tap_run out 0 python3 "$TMP/st.py"
tap_run out 0 python3 "$TMP/cnt.py"; before=$out
tap_run out 0 python3 "$ROOT/lib/usage.py" --json
tap_run out 0 python3 "$TMP/cnt.py"
[ "$out" = "$before" ]; tap_check $? "bk tokens --json (el pie de tmux) no ingiere" "got '$out' y antes '$before'"
r=0; [ -f "$HOME/.cache/barrilete/usage-$TODAY.json" ] || r=1
tap_check $r "el pie sigue escribiendo la caché de usage.py que lee el hub"
scen t4
tap_run out 0 python3 "$TMP/tr.py"
tap_run out 0 python3 -c "import sys; sys.path.insert(0, '$ROOT/lib'); import insights_store as S; S.connect().close()"
J usage.py tokens -- --json
[ "$out" = "2177" ]; tap_check $? "el pie con el store vacío (sin eventos de hoy) cae a la caché de transcripts" "got '$out'"
tap_run out 0 python3 "$TMP/cnt.py"
[ "$out" = "0" ]; tap_check $? "el pie con el store vacío no lo ingiere" "got '$out'"

# ---- bk tokens: el pie abre el store en solo lectura y sin esperar ----
scen t7
tap_run out 0 python3 "$TMP/tr.py"
J usage.py tokens -- --json
[ "$out" = "2177" ]; tap_check $? "el pie con el store ausente muestra lo de la caché de transcripts" "got '$out'"
r=0; [ ! -e "$XDG_STATE_HOME/bk/insights" ] || r=1
tap_check $r "el pie con el store ausente no crea la carpeta ni usage.db"
scen t8
tap_run out 0 python3 "$TMP/tr.py"
tap_run out 0 python3 "$TMP/st.py"
cat >"$TMP/hold.py" <<'PY'
import os, sqlite3, sys, time
c = sqlite3.connect(os.path.join(os.environ["XDG_STATE_HOME"], "bk", "insights", "usage.db"), isolation_level=None)
c.execute("BEGIN EXCLUSIVE")
open(sys.argv[1], "w").close()
time.sleep(5)
c.execute("ROLLBACK")
PY
python3 "$TMP/hold.py" "$TMP/held" & holder=$!
for _ in $(seq 50); do [ -e "$TMP/held" ] && break; sleep 0.1; done
tap_run out 0 python3 -c "
import json, subprocess, sys, time
t = time.time()
r = subprocess.run([sys.executable, '$ROOT/lib/usage.py', '--json'], capture_output=True, text=True)
print(round(time.time() - t, 1), json.loads(r.stdout)['tokens'])"
wait "$holder"
secs=${out% *}; tokens=${out#* }
[ "$tokens" = "2177" ]; tap_check $? "el pie con el store tomado por una ingesta muestra lo de la caché" "got '$tokens'"
[ "${secs%.*}" -lt 2 ]; tap_check $? "el pie con el store tomado responde en menos de 2 s" "tardó $secs s"
scen t9
tap_run out 0 python3 "$TMP/tr.py"
tap_run out 0 python3 "$TMP/st.py"
tap_run out 0 python3 -c "
import os, sqlite3
sqlite3.connect(os.path.join(os.environ['XDG_STATE_HOME'], 'bk', 'insights', 'usage.db')).execute(\"INSERT INTO schema_version VALUES (999, 'x')\").connection.commit()"
J usage.py tokens -- --json
[ "$out" = "2177" ]; tap_check $? "el pie con un store de un schema más nuevo cae a la caché" "got '$out'"

# ---- bk tokens: un store roto no apaga el pie ----
scen t6
tap_run out 0 python3 "$TMP/tr.py"
mkdir -p "$XDG_STATE_HOME/bk/insights"; echo "esto no es sqlite" >"$XDG_STATE_HOME/bk/insights/usage.db"
J usage.py tokens -- --json
[ "$out" = "2177" ]; tap_check $? "bk tokens --json con el store roto cae a la caché de transcripts y no se cae" "got '$out'"

# ---- bk tokens: lo mismo que antes ----
scen t5
tap_run out 0 python3 "$TMP/tr.py"
tap_run out 0 python3 "$ROOT/lib/usage.py"
tap_run out 0 python3 "$TMP/same.py" usage "$TMP/legacy.py"
[ "$out" = "igual" ]; tap_check $? "bk tokens da lo mismo que el escaneo de transcripts de antes (mismo JSON)" "got '$out'"
J usage.py tokens,messages -- --json
[ "$out" = "2177|4" ]; tap_check $? "bk tokens: un mensaje repetido cuenta una vez, el sintético no cuenta y el subagente sí" "got '$out'"

# ---- bk stats: del store ----
scen s1
tap_run out 0 python3 "$TMP/st.py"
J stats.py total_tokens,tokens,favorite,active_days,sessions -- --json
[ "$out" = '4900000|{"cr": 3000000, "cw1h": 0, "cw5": 200000, "in": 1600000, "out": 100000}|claude-opus-5-5|2|2' ]; tap_check $? "bk stats --json: totales, modelo favorito, días activos y sesiones salen del store (con las lecturas de caché)" "got '$out'"
J stats.py today,project -- --json
[ "$out" = '{"cost": 8.6, "tokens": 4800000}|{"cost": null, "tokens": 0}' ]; tap_check $? "bk stats --json: hoy sale del store; sin proyecto el proyecto es 0" "got '$out'"
J stats.py longest_session -- --json
[ "$out" = "82800.0" ]; tap_check $? "bk stats --json: la sesión más larga sale de los eventos de la sesión" "got '$out'"
BK_PROJECT="$TMP/pjA" J stats.py project -- --json
[ "$out" = '{"cost": 8.0, "tokens": 4400000}' ]; tap_check $? "bk stats --json: el proyecto de BK_PROJECT sale del store (Codex no entra)" "got '$out'"
tap_run out 0 python3 "$TMP/cnt.py"
[ "$out" = "4" ]; tap_check $? "bk stats --json ingiere (aunque no haya transcripts) y no borra nada del store" "got '$out'"

# ---- bk stats: la ingesta y las cachés ----
scen s2
tap_run out 0 python3 "$TMP/tr.py"
tap_run out 0 python3 "$ROOT/lib/stats.py" --json
tap_run out 0 python3 "$TMP/cnt.py"
[ "$out" = "5" ]; tap_check $? "bk stats ingiere los transcripts antes de leer el store" "got '$out'"
r=0; [ -f "$HOME/.cache/barrilete/stats.json" ] || r=1
tap_check $r "bk stats sigue escribiendo stats.json (lo lee herdr_hub.py y el backfill)"

# ---- bk stats: el store ilegible cae a la caché ----
scen s4
tap_run out 0 python3 "$TMP/tr.py"
mkdir -p "$XDG_STATE_HOME/bk/insights"; echo "esto no es sqlite" >"$XDG_STATE_HOME/bk/insights/usage.db"
J stats.py sessions,total_tokens -- --json
[ "$out" = "2|10077" ]; tap_check $? "bk stats --json con el store roto cae a la caché de transcripts y no se cae" "got '$out'"
tap_run out 0 python3 -c "
import subprocess, sys
r = subprocess.run([sys.executable, '$ROOT/lib/stats.py', '--json'], capture_output=True, text=True)
print('bk stats:' in r.stderr and 'Traceback' not in r.stderr)"
[ "$out" = "True" ]; tap_check $? "bk stats con el store roto avisa por stderr, sin traceback" "got '$out'"
cat >"$TMP/quiet.py" <<'PY'
import contextlib, io, os, sys
sys.path.insert(0, os.path.join(os.environ["ROOT"], "lib"))
import stats as ST
st = ST.scan({"offsets": {}, "msgs": {}, "sessions": {}})
buf = io.StringIO()
with contextlib.redirect_stdout(buf), contextlib.redirect_stderr(buf):
    s = ST.summary_or_cache(st, None, quiet=True)
print(s["total_tokens"], repr(buf.getvalue()))
PY
tap_run out 0 python3 "$TMP/quiet.py"
[ "$out" = "10077 ''" ]; tap_check $? "bk stats dentro de curses (r) cae a la caché sin escribir en la pantalla" "got '$out'"
scen s5
tap_run out 0 python3 "$TMP/tr.py"
tap_run out 0 python3 "$TMP/st.py"
tap_run out 0 python3 -c "
import os, sqlite3
sqlite3.connect(os.path.join(os.environ['XDG_STATE_HOME'], 'bk', 'insights', 'usage.db')).execute(\"INSERT INTO schema_version VALUES (999, 'x')\").connection.commit()"
J stats.py sessions,total_tokens -- --json
[ "$out" = "2|10077" ]; tap_check $? "bk stats --json con un store de un schema más nuevo cae a la caché" "got '$out'"

# ---- bk stats: lo mismo que antes ----
scen s3
tap_run out 0 python3 "$TMP/tr.py"
tap_run out 0 python3 "$TMP/same.py" stats "$TMP/legacy.py"
[ "$out" = "igual" ]; tap_check $? "bk stats da lo mismo que el escaneo de transcripts de antes (mismo JSON, sin sesiones)" "got '$out'"
J stats.py sessions,total_tokens -- --json
[ "$out" = "1|10077" ]; tap_check $? "bk stats: una sesión (la del subagente es de la misma) y los tokens de todos los días" "got '$out'"

# ---- la ingesta previa no falla con un store sano (choque con #134: ingest_first lee args.cmd) ----
scen s6
tap_run out 0 python3 "$TMP/tr.py"
tap_run out 0 python3 "$TMP/err.py" usage.py
[ "${out%%|*}" = "ok" ]; tap_check $? "bk tokens no avisa que la ingesta falló con un store sano" "got '$out'"
tap_run out 0 python3 "$TMP/err.py" stats.py --json
[ "${out%%|*}" = "ok" ]; tap_check $? "bk stats --json no avisa que la ingesta falló con un store sano" "got '$out'"

# ---- #111: las cachés propias ya no se escriben y sin store no hay números de reserva ----
scen n1
tap_run out 0 python3 "$TMP/tr.py"
tap_run out 0 python3 "$ROOT/lib/usage.py"
r=0; [ ! -e "$HOME/.cache/barrilete/usage-$TODAY.json" ] || r=1
tap_check $r "bk tokens ya no escribe usage-<fecha>.json"
tap_run out 0 python3 "$ROOT/lib/usage.py" --json
r=0; [ ! -e "$HOME/.cache/barrilete/usage-$TODAY.json" ] || r=1
tap_check $r "el pie (bk tokens --json) ya no escribe usage-<fecha>.json"
scen n2
tap_run out 0 python3 "$TMP/tr.py"
tap_run out 0 python3 "$ROOT/lib/stats.py" --json
r=0; [ ! -e "$HOME/.cache/barrilete/stats.json" ] || r=1
tap_check $r "bk stats ya no escribe stats.json"
scen n3
tap_run out 0 python3 "$TMP/tr.py"
tap_run out 0 python3 -c "import sys; sys.path.insert(0, '$ROOT/lib'); import insights_store as S; S.connect().close()"
J usage.py tokens -- --json
[ "$out" = "0" ]; tap_check $? "el pie con el store vacío dice cero: ya no escanea los transcripts" "got '$out'"
scen n4
tap_run out 0 python3 "$TMP/tr.py"
J usage.py tokens -- --json
[ "$out" = "0" ]; tap_check $? "el pie con el store ausente dice cero" "got '$out'"
r=0; [ ! -e "$XDG_STATE_HOME/bk/insights" ] || r=1
tap_check $r "el pie con el store ausente no crea el store"
scen n5
tap_run out 0 python3 "$TMP/tr.py"
mkdir -p "$XDG_STATE_HOME/bk/insights"; echo "esto no es sqlite" >"$XDG_STATE_HOME/bk/insights/usage.db"
J usage.py tokens -- --json
[ "$out" = "0" ]; tap_check $? "el pie con el store roto dice cero" "got '$out'"
scen n6
tap_run out 0 python3 "$TMP/tr.py"
tap_run out 0 python3 "$TMP/st.py"
tap_run out 0 python3 -c "
import os, sqlite3
sqlite3.connect(os.path.join(os.environ['XDG_STATE_HOME'], 'bk', 'insights', 'usage.db')).execute(\"INSERT INTO schema_version VALUES (999, 'x')\").connection.commit()"
J usage.py tokens -- --json
[ "$out" = "0" ]; tap_check $? "el pie con un store de un schema más nuevo dice cero" "got '$out'"
scen n7
tap_run out 0 python3 "$TMP/tr.py"
mkdir -p "$XDG_STATE_HOME/bk/insights"; echo "esto no es sqlite" >"$XDG_STATE_HOME/bk/insights/usage.db"
tap_run out 0 python3 -c "
import subprocess, sys
r = subprocess.run([sys.executable, '$ROOT/lib/stats.py', '--json'], capture_output=True, text=True)
print(r.returncode, r.stdout.strip() == '', 'bk stats:' in r.stderr, 'Traceback' not in r.stderr)"
[ "$out" = "1 True True True" ]; tap_check $? "bk stats --json con el store roto sale con 1 y avisa por stderr, sin traceback ni números de reserva" "got '$out'"
r=0; [ ! -e "$HOME/.cache/barrilete/stats.json" ] || r=1
tap_check $r "bk stats con el store roto tampoco deja stats.json"
r=0; grep -q "se borraron en #111" "$ROOT/docs/decisions/ADR-004-insights-consumo-de-tokens.md" || r=1
tap_check $r "ADR-004: las cachés propias se borraron en #111"

# ---- docs ----
r=0; grep -q "se borran en #111" "$ROOT/docs/decisions/ADR-004-insights-consumo-de-tokens.md" || r=1
tap_check $r "ADR-004 enmendado: las cachés propias se borran en #111"
r=0; grep -q "bk tokens. y .bk stats. leen del store" "$ROOT/README.md" || r=1
tap_check $r "README cuenta que bk tokens y bk stats leen el store"
tap_done
