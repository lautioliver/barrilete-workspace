#!/usr/bin/env bash
# shellcheck disable=SC2154  # tap_run asigna por nombre las variables que se leen después (out, before, after, keep)
# bk insights ingest, adapter de Codex (#107, ADR-004 del workspace): rollouts -> usage_events, con conciliación.
# Todo va a HOME, CODEX_HOME y XDG_STATE_HOME temporales; las fixtures salen de tests/fixtures/insights/codex/.
set -u
HERE="$(cd "$(dirname "$0")" && pwd)"; ROOT="$(dirname "$HERE")"
TMP=$(cd "$(mktemp -d)" && pwd -P)
cleanup() { rm -rf "$TMP"; }
# shellcheck disable=SC1091  # tap.sh se carga en tiempo de ejecución
. "$ROOT/scripts/agents/tap.sh"
tap_begin "tests/test_insights_codex.sh"
tap_at_exit cleanup
check_eq() { local r=0; [ "$1" = "$2" ] || r=1; tap_check "$r" "$3" "got '$1', want '$2'"; }   # el id es el tercero, literal

unset TMUX TMUX_PANE BK_ACCOUNT BK_BACKEND BK_TASK_DIR CODEX_HOME
export BK_BACKEND=tmux   # su backend, no el de por defecto (lib/checks.sh corre con BK_TEST_STRICT=1, #150)
export PYTHONPYCACHEPREFIX="$TMP/pycache"
FIX="$ROOT/tests/fixtures/insights/codex/sessions"
STORE="$ROOT/lib/insights_store.py"
export ROOT

# q.py: consulta el store sin crashear (lo que falta da "nodb"/"err:…", que el caso compara y falla)
cat >"$TMP/q.py" <<'PY'
import os, sqlite3, sys
state = os.environ.get("XDG_STATE_HOME") or os.path.expanduser("~/.local/state")
d = os.path.join(state, "bk", "insights")
db = os.path.join(d, "usage.db")
F = ("model", "session_id", "project", "input_tokens", "output_tokens", "cache_read_tokens", "cache_write_tokens",
     "cache_write_1h_tokens", "reasoning_tokens", "quality", "source", "provider", "harness", "occurred_at")
def v(x): return "null" if x is None else str(x)
def run(a):
    if not os.path.exists(db):
        return "nodb"
    c = sqlite3.connect(db)
    if a[0] == "count":
        return str(c.execute("select count(*) from usage_events where harness = 'codex'").fetchone()[0])
    if a[0] == "sess":
        return str(c.execute("select count(*) from usage_events where session_id = ?", (a[1],)).fetchone()[0])
    if a[0] == "ids":
        return ",".join(sorted(r[0] for r in c.execute("select event_id from usage_events where harness = 'codex'")))
    if a[0] == "row":
        r = c.execute("select " + ", ".join(F) + " from usage_events where event_id = ?", (a[1],)).fetchone()
        return "none" if r is None else "|".join(v(x) for x in r)
    if a[0] == "snap":
        return "\n".join(sorted("|".join(v(x) for x in r) for r in c.execute("select event_id, raw_ref, " + ", ".join(F) + " from usage_events where harness = 'codex'")))
    if a[0] == "recon":
        r = c.execute("select status, events_tokens, reported_tokens, compaction_tokens from codex_reconciliation where session_id = ?", (a[1],)).fetchone()
        return "none" if r is None else "|".join(v(x) for x in r)
    if a[0] == "nrecon":
        return str(c.execute("select count(*) from codex_reconciliation").fetchone()[0])
    if a[0] == "leak":
        return str(open(db, "rb").read().count(a[1].encode()))
    if a[0] == "refs":
        return str(c.execute("select count(*) from usage_events where harness = 'codex' and raw_ref like ?", (a[1] + "%",)).fetchone()[0])
    if a[0] == "src":
        r = c.execute("select offset, size, errors from ingestion_sources where path like ?", ("%" + a[1],)).fetchone()
        return "none" if r is None else " ".join(v(x) for x in r)
    return "?"
try:
    print(run(sys.argv[1:]))
except Exception as e:
    print("err:", type(e).__name__)
PY
# cut.py: copia un rollout sin sus últimas <n> líneas y con la siguiente cortada a <k> bytes (archivo a medio escribir)
cat >"$TMP/cut.py" <<'PY'
import sys
src, dst, drop, k = sys.argv[1], sys.argv[2], int(sys.argv[3]), int(sys.argv[4])
lines = open(src, "rb").read().splitlines(keepends=True)
keep, nxt = lines[:len(lines) - drop], lines[len(lines) - drop]
open(dst, "wb").write(b"".join(keep) + nxt[:k])
print(sum(len(x) for x in keep))
PY
# mixed.py: un rollout con token_count antes del primer record y otro después (la regla 9 no los mezcla)
cat >"$TMP/mixed.py" <<'PY'
import json, sys
def u(i, c, o): return {"input_tokens": i, "cached_input_tokens": c, "cache_write_input_tokens": 0, "output_tokens": o, "reasoning_output_tokens": 0, "total_tokens": i + o}
def tc(ts, total, last): return {"timestamp": ts, "type": "event_msg", "payload": {"type": "token_count", "info": {"total_token_usage": u(*total), "last_token_usage": u(*last)}}}
rows = [
    {"timestamp": "2026-11-21T10:00:00.000Z", "type": "session_meta", "payload": {"id": "cdx-0004", "session_id": "cdx-0004", "cwd": "/home/demo/proj", "model_provider": "openai"}},
    {"timestamp": "2026-11-21T10:00:01.000Z", "type": "turn_context", "payload": {"turn_id": "turn-1", "model": "gpt-6.2-sol"}},
    tc("2026-11-21T10:00:10.000Z", (100, 40, 10), (100, 40, 10)),
    {"timestamp": "2026-11-21T10:01:00.000Z", "ordinal": 1, "type": "token_usage_record", "payload": {"turn_id": "turn-1", "session_id": "cdx-0004", "response_id": "resp_m1", "usage": u(300, 100, 30)}},
    tc("2026-11-21T10:01:00.100Z", (400, 140, 40), (300, 100, 30)),
]
open(sys.argv[1], "w").write("".join(json.dumps(r, separators=(",", ":")) + "\n" for r in rows))
PY
scen() { export HOME="$TMP/$1/home" XDG_STATE_HOME="$TMP/$1/state" CODEX_HOME="$TMP/$1/home/.codex"; mkdir -p "$HOME" "$XDG_STATE_HOME" "$CODEX_HOME"; }
ingest() { tap_run out 0 python3 "$STORE" ingest; }

# ---- 1. las fixtures: cambio de modelo, compactación, token_count sin info ----
scen s1
cp -R "$FIX" "$CODEX_HOME/sessions"
ingest
tap_run out 0 python3 "$TMP/q.py" ids
check_eq "$out" "codex:cdx-0003:2,codex:cdx-0003:4,codex:cdx-0003:5,codex:resp_1,codex:resp_2,codex:resp_3,codex:resp_a,codex:resp_b,codex:resp_c" "un evento por record y, sin records, uno por token_count con uso (sin info ni repetidos)"
tap_run out 0 python3 "$TMP/q.py" row codex:resp_1
check_eq "$out" "gpt-6-luna|cdx-0001|proj|10267|139|13312|0|null|0|reported|codex-rollout|openai|codex|2026-11-20T12:00:10.000Z" "input sin la caché: input_tokens − cached_input_tokens va a input y la caché a cache_read"
tap_run out 0 python3 "$TMP/q.py" row codex:resp_2
check_eq "$out" "gpt-6-luna|cdx-0001|proj|7009|525|23552|0|null|11|reported|codex-rollout|openai|codex|2026-11-20T12:00:40.000Z" "el razonamiento queda dentro de la salida y se informa aparte"
tap_run out 0 python3 "$TMP/q.py" row codex:resp_3
check_eq "$(echo "$out" | cut -d'|' -f1)" "gpt-6.2-sol" "modelo por turno: el tercer evento es del modelo del segundo turn_context"
tap_run out 0 python3 "$TMP/q.py" row codex:resp_b
check_eq "$out" "gpt-6.2-sol|cdx-0002|proj|1194|119|243840|0|null|0|reported|codex-rollout|openai|codex|2026-11-20T13:05:00.500Z" "la llamada de compactación entra como un evento más"
tap_run out 0 python3 "$TMP/q.py" row codex:cdx-0003:4
check_eq "$out" "gpt-6.2-sol|cdx-0003|proj|600|80|600|0|null|10|derived|codex-rollout|openai|codex|2026-11-20T14:01:00.000Z" "sin records: el derived sale de last_token_usage, con el modelo vigente"
tap_run out 0 python3 "$TMP/q.py" sess cdx-0001
check_eq "$out" "3" "un token_count sin info no cuenta como 0: la sesión tiene sus 3 records y nada más"

# ---- 2. conciliación con el último total_token_usage ----
tap_run out 0 python3 "$TMP/q.py" recon cdx-0001
check_eq "$out" "ok|88267|88267|0" "concilia: la suma de los turnos es el último total_token_usage"
tap_run out 0 python3 "$TMP/q.py" recon cdx-0002
check_eq "$out" "ok|194425|194425|245153" "concilia sin la llamada de compactación, que no entra en total_token_usage"
tap_run out 0 python3 "$TMP/q.py" recon cdx-0003
check_eq "$out" "reset|2650|320|0" "un reinicio del acumulado queda marcado y no se corrige"
tap_run out 0 python3 "$TMP/q.py" row codex:cdx-0003:5
check_eq "$(echo "$out" | cut -d'|' -f4-6)" "200|20|100" "el evento del reinicio sale de last_token_usage, sin inventar un delta"

# ---- 3. reingesta idempotente ----
tap_run out 0 python3 "$TMP/q.py" snap
snap1="$out"
ingest
tap_run out 0 python3 "$TMP/q.py" snap
n=$(printf '%s\n' "$out" | wc -l | tr -d ' ')
r=0; [ "$out" = "$snap1" ] || r=1; [ "$n" = 9 ] || r=1
tap_check "$r" "ingestar dos veces da los mismos eventos"
tap_run out 0 python3 "$TMP/q.py" count
check_eq "$out" "9" "la reingesta no duplica eventos"
tap_run out 0 python3 "$TMP/q.py" leak "[omitido]"
check_eq "$out $n" "0 9" "el store no guarda el contenido de las filas"

# ---- 4. un archivo a medio escribir ----
scen s4
D="$CODEX_HOME/sessions/2026/11/20"; mkdir -p "$D"
SRC="$FIX/2026/11/20/rollout-2026-11-20T12-00-00-cdx-0001.jsonl"; P="$D/rollout-2026-11-20T12-00-00-cdx-0001.jsonl"
tap_run keep 0 python3 "$TMP/cut.py" "$SRC" "$P" 2 60
ingest
tap_run out 0 python3 "$TMP/q.py" count
check_eq "$out" "2" "a medio escribir: la línea cortada no se lee"
tap_run out 0 python3 "$TMP/q.py" src rollout-2026-11-20T12-00-00-cdx-0001.jsonl
check_eq "$out" "$keep $((keep + 60)) 0" "a medio escribir: el offset queda en la última línea completa y no cuenta como rota"
cp "$SRC" "$P"
ingest
tap_run out 0 python3 "$TMP/q.py" count
check_eq "$out" "3" "a medio escribir: al completarse la línea entra"
tap_run out 0 python3 "$TMP/q.py" recon cdx-0001
check_eq "$out" "ok|88267|88267|0" "a medio escribir: completo, concilia"

# ---- 5. no se mezclan las dos fuentes ----
scen s5
D="$CODEX_HOME/sessions/2026/11/21"; mkdir -p "$D"
tap_run out 0 python3 "$TMP/mixed.py" "$D/rollout-2026-11-21T10-00-00-cdx-0004.jsonl"
ingest
tap_run out 0 python3 "$TMP/q.py" ids
check_eq "$out" "codex:cdx-0004:1,codex:resp_m1" "el token_count posterior al primer record no da un derived"
tap_run out 0 python3 "$TMP/q.py" recon cdx-0004
check_eq "$out" "ok|440|440|0" "mezcla: derived antes y reported después concilian con el último total"

tap_done
