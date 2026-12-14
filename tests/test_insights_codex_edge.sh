#!/usr/bin/env bash
# shellcheck disable=SC2154  # tap_run asigna por nombre las variables que se leen después (out, before, after, keep)
# bk insights ingest, adapter de Codex, casos de borde (#107): modelo vigente, conciliación por rollout y entradas hostiles.
# Todo va a HOME, CODEX_HOME y XDG_STATE_HOME temporales; las fixtures salen de tests/fixtures/insights/codex/.
set -u
HERE="$(cd "$(dirname "$0")" && pwd)"; ROOT="$(dirname "$HERE")"
TMP=$(cd "$(mktemp -d)" && pwd -P)
cleanup() { rm -rf "$TMP"; }
# shellcheck disable=SC1091  # tap.sh se carga en tiempo de ejecución
. "$ROOT/scripts/agents/tap.sh"
tap_begin "tests/test_insights_codex_edge.sh"
tap_at_exit cleanup
check_eq() { local r=0; [ "$1" = "$2" ] || r=1; tap_check "$r" "$3" "got '$1', want '$2'"; }   # el id es el tercero, literal

unset TMUX TMUX_PANE BK_ACCOUNT BK_BACKEND BK_TASK_DIR CODEX_HOME
export BK_BACKEND=tmux   # su backend, no el de por defecto (lib/checks.sh corre con BK_TEST_STRICT=1, #150)
export PYTHONPYCACHEPREFIX="$TMP/pycache"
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
    if a[0] == "today":
        sys.path.insert(0, os.path.join(os.environ["ROOT"], "lib"))
        import insights_store as S
        t = S.day_totals(c)
        return "%s %s" % (t["messages"], t["tokens"])
    return "?"
try:
    print(run(sys.argv[1:]))
except Exception as e:
    print("err:", type(e).__name__)
PY
scen() { export HOME="$TMP/$1/home" XDG_STATE_HOME="$TMP/$1/state" CODEX_HOME="$TMP/$1/home/.codex"; mkdir -p "$HOME" "$XDG_STATE_HOME" "$CODEX_HOME"; }
ingest() { tap_run out 0 python3 "$STORE" ingest; }

# ---- 6. modelo sin turn_id y rollouts con el mismo session_id ----
cat >"$TMP/hostile.py" <<'PY'
import json, sys
def u(i, c, o): return {"input_tokens": i, "cached_input_tokens": c, "cache_write_input_tokens": 0, "output_tokens": o, "reasoning_output_tokens": 0, "total_tokens": i + o}
def meta(sid): return {"timestamp": "2026-11-21T11:00:00.000Z", "type": "session_meta", "payload": {"id": sid, "session_id": sid, "cwd": "/home/demo/proj"}}
def rec(rid, usage, **kw): return {"timestamp": "2026-11-21T11:01:00.000Z", "type": "token_usage_record", "payload": dict({"response_id": rid, "usage": usage}, **kw)}
bad = [meta("cdx-bad"),
       {"timestamp": "2026-11-21T11:00:01.000Z", "type": "compacted", "payload": {"compaction_response_id": [1]}},
       {"timestamp": "2026-11-21T11:00:02.000Z", "type": "turn_context", "payload": {"turn_id": {"x": 1}, "model": ["m"]}},
       rec("resp_big", {"input_tokens": 10 ** 30, "cached_input_tokens": 0, "output_tokens": 1}),
       rec(["resp_list"], u(5, 1, 1))]
good = [meta("cdx-good"),
        {"timestamp": "2026-11-21T11:00:01.000Z", "type": "turn_context", "payload": {"turn_id": "t1", "model": "gpt-6.2-sol"}},
        rec("resp_ok", u(50, 10, 5))]
dup = [meta("cdx-good"), rec("resp_dup", u(7, 1, 2))]
files = {"good": ("rollout-2026-11-21T11-30-00-cdx-good.jsonl", good), "dup": ("rollout-2026-11-21T12-00-00-cdx-dup.jsonl", dup), "bad": ("rollout-2026-11-21T11-00-00-cdx-bad.jsonl", bad)}
for name, rows in (files[k] for k in sys.argv[2:]):
    open(sys.argv[1] + "/" + name, "w").write("".join(json.dumps(r, separators=(",", ":")) + "\n" for r in rows))
PY
scen s6
D="$CODEX_HOME/sessions/2026/11/21"; mkdir -p "$D"
tap_run out 0 python3 "$TMP/hostile.py" "$D" good dup
ingest
tap_run out 0 python3 "$TMP/q.py" row codex:resp_ok
check_eq "$(echo "$out" | cut -d'|' -f1)" "gpt-6.2-sol" "el record sin turn_id toma el modelo vigente"
tap_run out 0 python3 "$TMP/q.py" nrecon
check_eq "$out" "2" "la conciliación es por rollout: dos con el mismo session_id no se pisan"

# ---- 7. un rollout con campos de tipo inesperado no frena la ingesta ----
scen s7
D="$CODEX_HOME/sessions/2026/11/21"; mkdir -p "$D"
tap_run out 0 python3 "$TMP/hostile.py" "$D" bad good
ingest
tap_run out 0 python3 "$TMP/q.py" ids
check_eq "$out" "codex:resp_ok" "hostil: tipos inesperados e enteros fuera de rango se descartan y el resto se ingesta"

# ---- 8. day_totals es de Claude Code: un evento de Codex del mismo día no lo cambia ----
cat >"$TMP/today.py" <<'PY'
import json, os, sys
from datetime import datetime, time, timezone
noon = datetime.combine(datetime.now().date(), time(12)).astimezone(timezone.utc).strftime("%Y-%m-%dT%H:%M:%S.000Z")
def w(path, rows):
    os.makedirs(os.path.dirname(path), exist_ok=True)
    open(path, "w").write("".join(json.dumps(r, separators=(",", ":")) + "\n" for r in rows))
if sys.argv[1] == "claude":
    w(os.path.expanduser("~/.claude/projects/-home-demo-proj/sess-today.jsonl"), [
        {"type": "assistant", "sessionId": "sess-today", "timestamp": noon, "cwd": "/home/demo/proj",
         "message": {"id": "m1", "model": "claude-opus-5-5", "content": [{"type": "text", "text": "[omitido]"}],
                     "usage": {"input_tokens": 2, "output_tokens": 10, "cache_creation_input_tokens": 100, "cache_read_input_tokens": 1000}}}])
else:
    u = {"input_tokens": 500, "cached_input_tokens": 100, "cache_write_input_tokens": 0, "output_tokens": 70, "reasoning_output_tokens": 0, "total_tokens": 570}
    day = datetime.now().date()
    w(os.path.join(os.environ["CODEX_HOME"], "sessions", "%d/%02d/%02d" % (day.year, day.month, day.day), "rollout-today-cdx-today.jsonl"), [
        {"timestamp": noon, "type": "session_meta", "payload": {"id": "cdx-today", "session_id": "cdx-today", "cwd": "/home/demo/proj"}},
        {"timestamp": noon, "type": "turn_context", "payload": {"turn_id": "t1", "model": "gpt-6.2-sol"}},
        {"timestamp": noon, "type": "token_usage_record", "payload": {"response_id": "resp_today", "turn_id": "t1", "usage": u}}])
PY
scen s8
tap_run out 0 python3 "$TMP/today.py" claude
ingest
tap_run before 0 python3 "$TMP/q.py" today
tap_run out 0 python3 "$TMP/today.py" codex
ingest
tap_run out 0 python3 "$TMP/q.py" row codex:resp_today
r=0; case "$out" in *"|codex|"*) ;; *) r=1;; esac; tap_check "$r" "day_totals: el evento de Codex del mismo día quedó en el store" "got '$out'"
tap_run after 0 python3 "$TMP/q.py" today
r=0; [ "$before" = "1 112" ] && [ "$after" = "$before" ] || r=1; tap_check "$r" "day_totals: un evento de Codex del mismo día no cambia los messages ni los tokens de Claude Code" "before '$before', after '$after'"

# ---- 9. el modelo sale del turn_context del turn_id del record, no del último ----
cat >"$TMP/turns.py" <<'PY'
import json, sys
u = {"input_tokens": 50, "cached_input_tokens": 10, "cache_write_input_tokens": 0, "output_tokens": 5, "reasoning_output_tokens": 0, "total_tokens": 55}
def tc(ts, tid, model): return {"timestamp": ts, "type": "turn_context", "payload": {"turn_id": tid, "model": model}}
def rec(ts, rid, **kw): return {"timestamp": ts, "type": "token_usage_record", "payload": dict({"response_id": rid, "usage": u}, **kw)}
rows = [{"timestamp": "2026-11-22T10:00:00.000Z", "type": "session_meta", "payload": {"id": "cdx-turns", "session_id": "cdx-turns", "cwd": "/home/demo/proj"}},
        tc("2026-11-22T10:00:01.000Z", "ta", "gpt-6-luna"),
        tc("2026-11-22T10:00:02.000Z", "tb", "gpt-6.2-sol"),
        rec("2026-11-22T10:00:03.000Z", "resp_ta", turn_id="ta"),
        rec("2026-11-22T10:00:04.000Z", "resp_tb", turn_id="tb"),
        rec("2026-11-22T10:00:05.000Z", "resp_none")]
open(sys.argv[1] + "/rollout-2026-11-22T10-00-00-cdx-turns.jsonl", "w").write("".join(json.dumps(r, separators=(",", ":")) + "\n" for r in rows))
PY
scen s9
D="$CODEX_HOME/sessions/2026/11/22"; mkdir -p "$D"
tap_run out 0 python3 "$TMP/turns.py" "$D"
ingest
tap_run out 0 python3 "$TMP/q.py" row codex:resp_ta
r=0; [ "$(echo "$out" | cut -d"|" -f1)" = "gpt-6-luna" ] || r=1; tap_check "$r" "modelo por turn_id: un record de un turno anterior al último turn_context lleva el modelo de su turno" "got '$out'"
tap_run out 0 python3 "$TMP/q.py" row codex:resp_tb
r=0; [ "$(echo "$out" | cut -d"|" -f1)" = "gpt-6.2-sol" ] || r=1; tap_check "$r" "modelo por turn_id: un record del último turno lleva el modelo de ese turno" "got '$out'"
tap_run out 0 python3 "$TMP/q.py" row codex:resp_none
r=0; [ "$(echo "$out" | cut -d"|" -f1)" = "gpt-6.2-sol" ] || r=1; tap_check "$r" "modelo por turn_id: un record sin turn_id cae al modelo vigente" "got '$out'"

tap_done
