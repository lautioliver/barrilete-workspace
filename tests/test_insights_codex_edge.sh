#!/usr/bin/env bash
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

tap_done
