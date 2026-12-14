#!/usr/bin/env bash
# bk insights ingest (#105, ADR-004 del workspace): el store SQLite de consumo y el adapter de Claude Code.
# Todo va a HOME y XDG_STATE_HOME temporales; las fixtures salen de tests/fixtures/insights/ y las que dependen del
# día de hoy se generan acá. Nada toca ~/.claude, ~/.cache ni ~/.local/state reales.
set -u
HERE="$(cd "$(dirname "$0")" && pwd)"; ROOT="$(dirname "$HERE")"
TMP=$(cd "$(mktemp -d)" && pwd -P)
PIDS=()
cleanup() { for p in "${PIDS[@]:-}"; do [ -n "$p" ] && kill "$p" 2>/dev/null; done; rm -rf "$TMP"; }
# shellcheck disable=SC1091  # tap.sh se carga en tiempo de ejecución
. "$ROOT/scripts/agents/tap.sh"
tap_begin "tests/test_insights_store.sh"
tap_at_exit cleanup
check_eq() { local r=0; [ "$1" = "$2" ] || r=1; tap_check "$r" "$3" "got '$1', want '$2'"; }   # el id es el tercero, literal

unset TMUX TMUX_PANE BK_ACCOUNT BK_BACKEND BK_TASK_DIR
export BK_BACKEND=tmux   # su backend, no el de por defecto (lib/checks.sh corre con BK_TEST_STRICT=1, #150)
export PYTHONPYCACHEPREFIX="$TMP/pycache"
FIX="$ROOT/tests/fixtures/insights/claude/projects"
STORE="$ROOT/lib/insights_store.py"

# q.py: consulta el store sin crashear (un store que falta o es otro da "nodb"/"err", que el caso compara y falla)
cat >"$TMP/q.py" <<'PY'
import os, sqlite3, sys
sys.path.insert(0, os.path.join(os.environ["ROOT"], "lib"))
state = os.environ.get("XDG_STATE_HOME") or os.path.expanduser("~/.local/state")
d = os.path.join(state, "bk", "insights")
db = os.path.join(d, "usage.db")
F = ("model", "session_id", "project", "input_tokens", "output_tokens", "cache_read_tokens", "cache_write_tokens",
     "cache_write_1h_tokens", "reasoning_tokens", "quality", "source", "occurred_at", "raw_ref")
def v(x): return "null" if x is None else str(x)
def run(a):
    if a[0] == "perm":
        return "%o %o" % (os.stat(d).st_mode & 0o777, os.stat(db).st_mode & 0o777)
    if a[0] == "fsize":
        return str(os.path.getsize(a[1]))
    if a[0] == "leak":
        return str(open(db, "rb").read().count(a[1].encode()))
    if not os.path.exists(db):
        return "nodb"
    c = sqlite3.connect(db)
    if a[0] == "count":
        return str(c.execute("select count(*) from usage_events").fetchone()[0])
    if a[0] == "sum":
        r = c.execute("select sum(input_tokens), sum(output_tokens), sum(cache_write_tokens), sum(cache_read_tokens) from usage_events").fetchone()
        return " ".join(v(x) for x in r)
    if a[0] == "snap":
        return "\n".join(sorted("|".join(v(x) for x in r) for r in c.execute("select event_id, " + ", ".join(F) + " from usage_events")))
    if a[0] == "row":
        r = c.execute("select " + ", ".join(F) + " from usage_events where event_id = ?", ("claude:" + a[1],)).fetchone()
        return "none" if r is None else "|".join(v(x) for x in r)
    if a[0] == "cols":
        return ",".join(sorted(r[1] for r in c.execute("pragma table_info(usage_events)")))
    if a[0] == "srccols":
        return ",".join(sorted(r[1] for r in c.execute("pragma table_info(ingestion_sources)")))
    if a[0] == "version":
        return str(c.execute("select max(version) from schema_version").fetchone()[0])
    if a[0] == "versions":
        return " ".join(str(r[0]) for r in c.execute("select version from schema_version order by version"))
    if a[0] == "tables":
        return ",".join(sorted(r[0] for r in c.execute("select name from sqlite_master where type = 'table' and name not like 'sqlite_%'")))
    if a[0] == "src":
        r = c.execute("select offset, size, errors from ingestion_sources where path like ?", ("%" + a[1],)).fetchone()
        return "none" if r is None else " ".join(v(x) for x in r)
    if a[0] == "today":
        import insights_store as S
        t = S.day_totals(c)
        b = t["breakdown"]
        return " ".join(str(x) for x in (t["messages"], t["tokens"], b["in"], b["out"], b["cw5"], b["cw1h"], b["cr"]))
    return "?"
try:
    print(run(sys.argv[1:]))
except Exception as e:
    print("err:", type(e).__name__)
PY
cat >"$TMP/u.py" <<'PY'
import json, subprocess, sys, os
r = subprocess.run([sys.executable, os.path.join(os.environ["ROOT"], "lib", "usage.py"), "--json"], capture_output=True, text=True)
j = json.loads(r.stdout)
b = j["breakdown"]
print(j["messages"], j["tokens"], b["in"], b["out"], b["cw5"], b["cw1h"], b["cr"])
PY
cat >"$TMP/mkstats.py" <<'PY'
import json, os
from datetime import date, timedelta
d = lambda n: (date.today() - timedelta(days=n)).isoformat()
msgs = {"msg_A": [d(5), "claude-opus-5-5", "proj", 2, 123, 0, 17174, 27599],
        "msg_X": [d(5), "claude-sonnet-5-5", "demo-proj", 10, 20, 30, 40, 50],
        "msg_old": [d(61), "claude-opus-5-5", "proj", 1, 1, 1, 1, 1]}
p = os.path.expanduser("~/.cache/barrilete/stats.json")
os.makedirs(os.path.dirname(p), exist_ok=True)
json.dump({"offsets": {}, "msgs": msgs, "sessions": {}}, open(p, "w"))
PY
cat >"$TMP/mktoday.py" <<'PY'
import json, os, sys
from datetime import datetime, time, timedelta, timezone
def iso(days_ago, h):
    t = datetime.combine(datetime.now().date() - timedelta(days=days_ago), time(h)).astimezone(timezone.utc)
    return t.strftime("%Y-%m-%dT%H:%M:%S.000Z")
def row(mid, model, ts, u, sid="sess-t", cwd="/home/demo/proj", extra=None):
    e = {"type": "assistant", "sessionId": sid, "timestamp": ts, "cwd": cwd,
         "message": {"id": mid, "model": model, "content": [{"type": "text", "text": "[omitido]"}], "usage": u}}
    e.update(extra or {})
    return json.dumps(e)
def u(i, o, cw, cw1h, cr):
    return {"input_tokens": i, "output_tokens": o, "cache_creation_input_tokens": cw, "cache_read_input_tokens": cr,
            "cache_creation": {"ephemeral_5m_input_tokens": cw - cw1h, "ephemeral_1h_input_tokens": cw1h}}
base = os.path.expanduser("~/.claude/projects/-home-demo-proj")
os.makedirs(base + "/sess-t/subagents", exist_ok=True)
open(base + "/sess-t.jsonl", "w").write("\n".join([
    row("t1", "claude-opus-5-5", iso(0, 12), u(2, 10, 100, 0, 1000)),
    row("t1", "claude-opus-5-5", iso(0, 12), u(2, 50, 100, 0, 1000)),
    row("t2", "claude-sonnet-5-5", iso(0, 13), u(7, 70, 900, 400, 5000)),
    row("t3", "claude-opus-5-5", iso(1, 12), u(9, 90, 0, 0, 9)),
    row("t9", "<synthetic>", iso(0, 14), u(0, 0, 0, 0, 0))]) + "\n")
open(base + "/sess-t/subagents/agent-x.jsonl", "w").write(
    row("t4", "claude-haiku-5-5", iso(0, 15), u(4, 80, 500, 0, 1000), extra={"isSidechain": True, "agentId": "x"}) + "\n")
PY
export ROOT
sz=""; before=""   # los llena tap_run
scen() { export HOME="$TMP/$1/home" XDG_STATE_HOME="$TMP/$1/state"; mkdir -p "$HOME" "$XDG_STATE_HOME"; }
ingest() { tap_run out 0 python3 "$STORE" ingest; }
# una fila de un transcript: aline <id> <output> [<ts>]; con "SECRETO-…" en el texto, que no puede llegar al store
aline() { printf '{"type":"assistant","sessionId":"sess-4","timestamp":"%s","cwd":"/home/demo/proj","message":{"id":"%s","model":"claude-opus-5-5","content":[{"type":"text","text":"SECRETO-RESPUESTA"}],"usage":{"input_tokens":1,"output_tokens":%s,"cache_creation_input_tokens":0,"cache_read_input_tokens":0}}}\n' "${3:-2026-11-22T09:00:00.000Z}" "$1" "$2"; }

# ---- 1. backfill y transcripts: dos pasadas, sin pisar ----
scen s1
tap_run out 0 python3 "$TMP/mkstats.py"
tap_run out 0 python3 "$STORE" ingest
tap_run out 0 python3 "$TMP/q.py" row msg_X
check_eq "$out" "claude-sonnet-5-5|null|demo-proj|10|20|50|70|40|null|backfill|stats-cache|$(python3 -c 'from datetime import date,timedelta;print((date.today()-timedelta(days=5)).isoformat())')T12:00:00.000Z|null" "backfill: fila sin sesión, razonamiento ni raw_ref, con la escritura de 1h"
tap_run out 0 python3 "$TMP/q.py" row msg_old
check_eq "$out" "none" "backfill: lo de más de 60 días no entra"
tap_run out 0 python3 "$TMP/q.py" row msg_A
check_eq "${out#*|}" "null|proj|2|123|27599|17174|17174|null|backfill|stats-cache|$(python3 -c 'from datetime import date,timedelta;print((date.today()-timedelta(days=5)).isoformat())')T12:00:00.000Z|null" "backfill: sin transcript, msg_A queda como backfill"
mkdir -p "$HOME/.claude" && cp -R "$FIX" "$HOME/.claude/projects"
ingest
tap_run out 0 python3 "$TMP/q.py" row msg_A
a_ref="${out##*|}"; out="${out%|*}"
check_eq "$out" "claude-opus-5-5|sess-0001|proj|2|123|27599|17174|17174|null|reported|claude-transcript|2026-11-20T10:00:02.000Z" "transcript: el reported pisa al backfill y queda el streaming de mayor output"
case "$a_ref" in "$HOME/.claude/projects/-home-demo-proj/sess-0001.jsonl:"[0-9]*) r=0 ;; *) r=1 ;; esac
tap_check "$r" "transcript: raw_ref es ruta y offset" "got '$a_ref'"
tap_run out 0 python3 "$TMP/q.py" row msg_S
check_eq "$out" "none" "transcript: el modelo <synthetic> se descarta"
tap_run out 0 python3 "$TMP/q.py" row msg_D
check_eq "${out%|*|*|*}" "claude-haiku-5-5|sess-0001|proj|4|80|1000|500|0|null|reported" "subagente: su consumo cuenta en la sesión madre"
tap_run out 0 python3 "$TMP/q.py" row msg_B
check_eq "${out%|*|*|*}" "claude-opus-5-5|sess-0001|proj|3|64|44773|2400|0|null|reported" "transcript: escritura solo de 5m deja 0 en la de 1h, no null"
tap_run out 0 python3 "$TMP/q.py" count
check_eq "$out" "5" "dedupe global: msg_A en dos archivos y repetido por streaming es un evento"
tap_run out 0 python3 "$TMP/q.py" sum
check_eq "$out" "24 587 20144 133422" "totales de las dos fuentes sin doble conteo"
tap_run out 0 python3 "$TMP/q.py" snap
snap2="$out"
ingest
tap_run out 0 python3 "$TMP/q.py" snap
r=0; [ "$out" = "$snap2" ] || r=1; [ "$out" != nodb ] || r=1
tap_check "$r" "ingestar dos veces da los mismos eventos"
tap_run out 0 python3 "$TMP/q.py" src sess-0001.jsonl
tap_run sz 0 python3 "$TMP/q.py" fsize "$HOME/.claude/projects/-home-demo-proj/sess-0001.jsonl"
check_eq "$out" "$sz $sz 0" "fuente: offset y tamaño del archivo, sin errores"
tap_run out 0 python3 "$TMP/q.py" version
check_eq "$out" "$(python3 -c 'import sys;sys.path.insert(0,sys.argv[1]);import insights_store as S;print(len(S.MIGRATIONS))' "$ROOT/lib")" "schema_version en la última migración"
# Un merge que pisa una migración con otra deja un hueco o una tabla de menos: las versiones van de 1 a n sin saltos y
# cada migración deja su tabla (#119: 2, #120: 3 attribution_links, #121: 4 model_prices, #107: 5 codex_reconciliation).
tap_run out 0 python3 "$TMP/q.py" versions
check_eq "$out" "$(python3 -c 'import sys;sys.path.insert(0,sys.argv[1]);import insights_store as S;print(" ".join(str(i) for i in range(1, len(S.MIGRATIONS) + 1)))' "$ROOT/lib")" "schema_version: las migraciones aplicadas van de 1 a n sin saltos"
tap_run out 0 python3 "$TMP/q.py" versions
r=0; [ "$out" = "1 2 3 4 5 6 7" ] || r=1; tap_check "$r" "schema_version: occurred_at (2), attribution_links (3), model_prices (4), codex_reconciliation (5), marcas (6) y pr_outcomes con título y reviews (7) aplicadas" "got '$out'"
tap_run out 0 python3 "$TMP/q.py" tables
r=0; [ "$out" = "attribution_links,codex_reconciliation,ingestion_sources,insight_marks,model_prices,pr_outcomes,schema_version,usage_events" ] || r=1; tap_check "$r" "el store tiene las tablas de todas las migraciones" "got '$out'"
tap_run out 0 python3 "$TMP/q.py" perm
check_eq "$out" "700 600" "carpeta 0700 y base 0600"

# ---- 2. un transcript que crece, se acorta y se escribe a medio ----
scen s2
P="$HOME/.claude/projects/-home-demo-proj"; mkdir -p "$P"; F="$P/sess-4.jsonl"
{ printf '{"type":"user","sessionId":"sess-4","timestamp":"2026-11-22T08:00:00.000Z","cwd":"/home/demo/proj","message":{"role":"user","content":"SECRETO-PROMPT"}}\n'; aline msg_S1 9; } >"$F"
ingest
tap_run out 0 python3 "$TMP/q.py" row msg_S1
check_eq "${out#*|*|*|*|}" "9|0|0|null|null|reported|claude-transcript|2026-11-22T09:00:00.000Z|$F:$(python3 -c 'import sys;print(len(open(sys.argv[1],"rb").readline()))' "$F")" "streaming: la primera pasada guarda el output parcial"
aline msg_S1 123 >>"$F"; ingest
tap_run out 0 python3 "$TMP/q.py" row msg_S1
check_eq "$(echo "$out" | cut -d'|' -f5)" "123" "streaming: la pasada siguiente sube el output"
aline msg_S1 50 >>"$F"; ingest
tap_run out 0 python3 "$TMP/q.py" row msg_S1
check_eq "$(echo "$out" | cut -d'|' -f5)" "123" "streaming: un output menor no pisa al mayor"
tap_run out 0 python3 "$TMP/q.py" count
check_eq "$out" "1" "streaming: sigue siendo un evento"
printf '{"type":"assistant","sessionId":"sess-4","timestamp":"2026-11-22T09:01:00.000Z","message":{"id":"msg_N","usage":{"input_tokens":1}}}\n' >>"$F"
printf '{"type":"assistant","sessionId":"sess-4","timestamp":"2026-11-22T09:02:00.000Z","cwd":"/home/demo/proj","message":{"id":"msg_R","model":"claude-opus-5-5","usage":{"input_tokens":1,"output_tokens":100,"output_tokens_details":{"thinking_tokens":40}}}}\n' >>"$F"
ingest
tap_run out 0 python3 "$TMP/q.py" row msg_N
check_eq "${out%|*|*|*}" "null|sess-4|null|1|null|null|null|null|null|reported" "campos ausentes: quedan en null, no en 0"
tap_run out 0 python3 "$TMP/q.py" row msg_R
check_eq "$(echo "$out" | cut -d'|' -f5,9)" "100|40" "el razonamiento se guarda aparte"
tap_run out 0 python3 "$TMP/q.py" cols
check_eq "$out" "cache_read_tokens,cache_write_1h_tokens,cache_write_tokens,event_id,harness,input_tokens,model,occurred_at,output_tokens,project,provider,quality,raw_ref,reasoning_tokens,session_id,source" "usage_events: las columnas del contrato, ninguna de contenido"
tap_run out 0 python3 "$TMP/q.py" srccols
check_eq "$out" "errors,offset,path,size,updated_at" "ingestion_sources: ruta, offset, tamaño y errores"
tap_run out 0 python3 "$TMP/q.py" leak SECRETO
check_eq "$out" "0" "ninguna columna guarda contenido de mensajes"
# a medio escribir: la línea sin salto no se lee ni cuenta como error
tap_run before 0 python3 "$TMP/q.py" fsize "$F"
printf '{"type":"assistant","sessionId":"sess-4","timestamp":"2026-11-22T09:03:00.000Z","message":{"id":"msg_P","model":"claude-opus-5-5","usage":{"input_tokens":1,"output_tokens":' >>"$F"
ingest
tap_run out 0 python3 "$TMP/q.py" row msg_P
check_eq "$out" "none" "a medio escribir: la línea incompleta no entra"
tap_run out 0 python3 "$TMP/q.py" src sess-4.jsonl
tap_run sz 0 python3 "$TMP/q.py" fsize "$F"
check_eq "$out" "$before $sz 0" "a medio escribir: el offset queda antes de la línea y sin errores"
printf '7}}}\n' >>"$F"; ingest
tap_run out 0 python3 "$TMP/q.py" row msg_P
check_eq "$(echo "$out" | cut -d'|' -f5)" "7" "a medio escribir: al completarse la línea entra"
printf 'esto no es json\n' >>"$F"; ingest; ingest
tap_run out 0 python3 "$TMP/q.py" src sess-4.jsonl
check_eq "${out##* }" "1" "una línea rota se cuenta una vez en errors y no frena al resto"
tap_run out 0 python3 "$TMP/q.py" count
count_before="$out"
case "$count_before" in [0-9]*) ;; *) count_before=-1 ;; esac
# truncado: el archivo queda más corto que el offset; se relee desde cero sin duplicar
{ aline msg_S1 123; aline msg_T 5 2026-11-22T10:00:00.000Z; } >"$F"
ingest
tap_run out 0 python3 "$TMP/q.py" row msg_T
check_eq "$(echo "$out" | cut -d'|' -f5)" "5" "truncado: se relee desde cero y entra lo nuevo"
tap_run out 0 python3 "$TMP/q.py" count
check_eq "$out" "$((count_before + 1))" "truncado: no duplica lo que ya estaba"
tap_run out 0 python3 "$TMP/q.py" src sess-4.jsonl
tap_run sz 0 python3 "$TMP/q.py" fsize "$F"
check_eq "$out" "$sz $sz 0" "truncado: el offset sigue al archivo nuevo y los errores se reinician"

# ---- 3. los totales de hoy coinciden con bk tokens (lib/usage.py) ----
scen s3
tap_run out 0 python3 "$TMP/mktoday.py"
ingest
tap_run out 0 python3 "$TMP/q.py" today
store_today="$out"
tap_run out 0 python3 "$TMP/u.py"
check_eq "$store_today" "$out" "hoy: mismos mensajes, tokens y desglose que bk tokens"

# ---- 4. bk insights ingest, el lock y la ayuda ----
scen s4
mkdir -p "$HOME/.claude" && cp -R "$FIX" "$HOME/.claude/projects"
tap_run out 0 "$ROOT/bin/bk" insights ingest
tap_run out 0 python3 "$TMP/q.py" count
check_eq "$out" "4" "bk insights ingest importa los transcripts"
tap_run out 0 "$ROOT/bin/bk" insights ingest
tap_run out 0 python3 "$TMP/q.py" sum
check_eq "$out" "14 567 20074 133372" "bk insights ingest dos veces: los mismos totales"
cat >"$TMP/hold.py" <<'PY'
import fcntl, os, sys, time
os.makedirs(os.path.dirname(sys.argv[1]), exist_ok=True)
f = open(sys.argv[1], "a+")
fcntl.flock(f, fcntl.LOCK_EX)
open(sys.argv[2], "w").close()
for _ in range(200):
    if os.path.exists(sys.argv[3]):
        break
    time.sleep(0.1)
PY
python3 "$TMP/hold.py" "$XDG_STATE_HOME/bk/insights/usage.lock" "$TMP/held" "$TMP/release" &
PIDS+=("$!")
for _ in $(seq 50); do [ -e "$TMP/held" ] && break; sleep 0.1; done
tap_run out 0 python3 "$STORE" ingest
case "$out" in *"otra ingesta"*) r=0 ;; *) r=1 ;; esac
tap_check "$r" "lock: con otra ingesta en curso avisa y no corre" "got '$out'"
touch "$TMP/release"; wait "${PIDS[0]}"
tap_run out 0 "$ROOT/bin/bk" --help
case "$out" in *"insights ingest"*) r=0 ;; *) r=1 ;; esac
tap_check "$r" "ayuda de bk: lista insights ingest"
grep -q 'bk insights ingest' "$ROOT/README.md"; tap_check $? "README: cuenta bk insights ingest"

# una migración cortada a medias (tablas sin schema_version) no deja el store roto
scen s5
mkdir -p "$HOME/.claude" && cp -R "$FIX" "$HOME/.claude/projects"
cat >"$TMP/half.py" <<'PY'
import os, sqlite3, sys
sys.path.insert(0, os.path.join(os.environ["ROOT"], "lib"))
import insights_store as S
d = os.path.join(os.environ["XDG_STATE_HOME"], "bk", "insights"); os.makedirs(d, exist_ok=True)
c = sqlite3.connect(os.path.join(d, "usage.db"))
for sql in S.MIGRATIONS[0][1]:
    c.execute(sql)
c.commit()
PY
tap_run out 0 python3 "$TMP/half.py"
tap_run out 0 python3 "$STORE" ingest
tap_run out 0 python3 "$TMP/q.py" count
check_eq "$out" "4" "migración cortada a medias: la siguiente pasada la termina"

# ---- 5. #117: lectura por bloques, permisos preexistentes y un solo formato de occurred_at ----
# blk.py: ingesta un transcript de ~3 MB con open() espiado y cuenta cuánto se pidió leer de una vez.
cat >"$TMP/blk.py" <<'PY'
import os, sys
sys.path.insert(0, os.path.join(os.environ["ROOT"], "lib"))
import insights_store as S
class Spy:
    def __init__(self, f, st): self.f, self.st = f, st
    def read(self, n=-1):
        if n is None or n < 0: self.st["unbounded"] += 1
        else: self.st["max"] = max(self.st["max"], n)
        return self.f.read(n)
    def readline(self, *a): self.st["unbounded"] += 1; return self.f.readline(*a)
    def readlines(self, *a): self.st["unbounded"] += 1; return self.f.readlines(*a)
    def __iter__(self): self.st["unbounded"] += 1; return iter(self.f)
    def __enter__(self): return self
    def __exit__(self, *a): return self.f.__exit__(*a)
    def __getattr__(self, k): return getattr(self.f, k)
st = {"max": 0, "unbounded": 0}
S.open = lambda p, m="r", *a, **k: Spy(open(p, m, *a, **k), st) if "b" in m else open(p, m, *a, **k)
p = os.path.join(os.environ["HOME"], "big.jsonl")
line = ('{"type":"assistant","sessionId":"s","timestamp":"2026-11-22T09:00:00.000Z","cwd":"/home/demo/proj",'
        '"message":{"id":"%s","model":"m","usage":{"input_tokens":1,"output_tokens":2}},"pad":"' + "x" * 900 + '"}\n')
with open(p, "w") as f:
    for i in range(3000):
        f.write(line % ("msg_b%d" % i))
    f.write('{"type":"assistant","message":{"id":"msg_half"')   # la última, sin salto final
size = os.path.getsize(p)
c = S.connect()
n = S.ingest_file(c, p)
off = c.execute("select offset from ingestion_sources").fetchone()[0]
print("n=%d unbounded=%d bounded=%d off_ok=%d" % (n, st["unbounded"], int(0 < st["max"] <= 256 * 1024), int(off == size - len('{"type":"assistant","message":{"id":"msg_half"'))))
PY
scen s6
tap_run out 0 python3 "$TMP/blk.py"
r=0; [ "$out" = "n=3000 unbounded=0 bounded=1 off_ok=1" ] || r=1; tap_check "$r" "ingest: lee por bloques acotados y confirma el offset hasta la última línea completa" "got '$out'"

scen s7
mkdir -p "$XDG_STATE_HOME/bk/insights"
chmod 755 "$XDG_STATE_HOME/bk/insights"; : >"$XDG_STATE_HOME/bk/insights/usage.db"; chmod 644 "$XDG_STATE_HOME/bk/insights/usage.db"
mkdir -p "$HOME/.claude" && cp -R "$FIX" "$HOME/.claude/projects"
ingest
tap_run out 0 python3 "$TMP/q.py" perm
r=0; [ "$out" = "700 600" ] || r=1; tap_check "$r" "permisos: carpeta y base preexistentes en 0755/0644 quedan en 0700/0600" "got '$out'"

# occurred_at: un solo formato (milisegundos y Z), también al ordenar y en las filas ya guardadas
cat >"$TMP/fmt.py" <<'PY'
import os, re, sqlite3, sys
sys.path.insert(0, os.path.join(os.environ["ROOT"], "lib"))
import insights_store as S
d = os.path.join(os.environ["XDG_STATE_HOME"], "bk", "insights"); os.makedirs(d, exist_ok=True)
db = os.path.join(d, "usage.db")
if sys.argv[1] == "legacy":   # un store de la versión 1 con una fila del backfill en el formato viejo
    c = sqlite3.connect(db)
    c.execute("CREATE TABLE schema_version (version INTEGER PRIMARY KEY, applied_at TEXT NOT NULL)")
    for sql in S.MIGRATIONS[0][1]:
        c.execute(sql)
    c.execute("INSERT INTO schema_version VALUES (1, 'x')")
    c.execute("INSERT INTO usage_events (event_id, occurred_at, source, provider, harness, quality) "
              "VALUES ('claude:old', '2026-11-22T12:00:00Z', 'stats-cache', 'anthropic', 'claude-code', 'backfill')")
    c.commit()
else:
    c = sqlite3.connect(db)
    rows = [r[0] for r in c.execute("select occurred_at from usage_events order by occurred_at")]
    ok = all(re.fullmatch(r"\d{4}-\d\d-\d\dT\d\d:\d\d:\d\d\.\d{3}Z", r) for r in rows)
    print("%d %s" % (int(ok and len(rows) > 0), c.execute("select event_id from usage_events order by occurred_at").fetchall()))
PY
cat >"$TMP/edge.py" <<'PY'
import json, os, sys
sys.path.insert(0, os.path.join(os.environ["ROOT"], "lib"))
import insights_store as S
c = S.connect()
json.dump({"msgs": {"bf": ["2026-11-22", "m", "p", 1, 1, 0, 0, 0]}}, open(os.path.join(os.environ["HOME"], "stats.json"), "w"))
S.backfill(c, stats=os.path.join(os.environ["HOME"], "stats.json"), today=__import__("datetime").date(2026, 11, 23))
ev = S.claude_event({"type": "assistant", "timestamp": "2026-11-22T12:00:00.500Z", "message": {"id": "tr", "model": "m", "usage": {"input_tokens": 1}}}, "r")
S.upsert(c, [ev])
c.commit()
PY
scen s8
tap_run out 0 python3 "$TMP/edge.py"
tap_run out 0 python3 "$TMP/fmt.py" check
r=0; [ "$out" = "1 [('claude:bf',), ('claude:tr',)]" ] || r=1; tap_check "$r" "occurred_at: backfill y transcript en el mismo formato y ordenados en el borde del mediodía" "got '$out'"
scen s9
tap_run out 0 python3 "$TMP/fmt.py" legacy
ingest
tap_run out 0 python3 "$TMP/fmt.py" check
r=0; [ "$out" = "1 [('claude:old',)]" ] || r=1; tap_check "$r" "occurred_at: la migración normaliza las filas ya guardadas" "got '$out'"
tap_run out 0 python3 "$TMP/q.py" version
r=0; [ "$out" = "7" ] || r=1; tap_check "$r" "schema_version en la última (7) tras migrar un store de la versión 1" "got '$out'"

tap_done
