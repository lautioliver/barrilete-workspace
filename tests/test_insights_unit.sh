#!/usr/bin/env bash
# shellcheck disable=SC2154,SC2319  # tap_run asigna por nombre las variables que se leen después (out); tap_check recibe $? de la aserción inmediata
# La unidad por issue de efficiency y compare es una sola (#136, ADR-004 decisión 5): las dos leen pr_outcomes del store,
# y --refresh y --repo significan lo mismo. Todo va a HOME y XDG_STATE_HOME temporales; `gh` es un falso en el PATH (sin
# FAKE_GH_JSON falla: efficiency no puede necesitarlo para leer los PRs) y ~/proj es un git con un remoto de GitHub inventado.
set -u
HERE="$(cd "$(dirname "$0")" && pwd)"; ROOT="$(dirname "$HERE")"
TMP=$(cd "$(mktemp -d)" && pwd -P)
cleanup() { rm -rf "$TMP"; }
# shellcheck disable=SC1091  # tap.sh se carga en tiempo de ejecución
. "$ROOT/scripts/agents/tap.sh"
tap_begin "tests/test_insights_unit.sh"
tap_at_exit cleanup

unset TMUX TMUX_PANE BK_ACCOUNT BK_BACKEND BK_TASK_DIR CODEX_HOME
export BK_BACKEND=tmux   # su backend, no el de por defecto (lib/checks.sh corre con BK_TEST_STRICT=1, #150)
export PYTHONPYCACHEPREFIX="$TMP/pycache" TZ=America/Argentina/Buenos_Aires ROOT TMP

mkdir -p "$TMP/bin"
cat >"$TMP/bin/gh" <<'SH'
#!/bin/sh
echo "$*" >>"${FAKE_GH_LOG:-/dev/null}"
[ -f "${FAKE_GH_JSON:-/nonexistent}" ] || exit 1
cat "$FAKE_GH_JSON"
SH
chmod +x "$TMP/bin/gh"
export PATH="$TMP/bin:$PATH"

# gen.py: el store con sesiones y PRs ya en pr_outcomes, y el repo ~/proj (remoto acme/proj).
#   sA implementer issue 1 (1.000.000)  sB review pr 10 (500.000)   => PR 10 (issue 1): 1.500.000 tokens, 6,00
#   sC implementer issue 2 (250.000)    sD review pr 11 (250.000)    sE review pr 12 (500.000)
#                                                                    => PR 12 (issue 2, PRs 11 cerrado y 12): 1.000.000, 4,00
#   sF review pr 14 abierto (100.000)                                => PR 14 abierto: 100.000, 0,40
#   PR 13 mergeado sin issue (una segunda rama del issue 1 que no lo cierra): es su propia unidad, sin sesiones.
cat >"$TMP/gen.py" <<'PY'
import os, subprocess, sys
sys.path.insert(0, os.path.join(os.environ["ROOT"], "lib"))
import insights_store as S
repo = os.path.join(os.environ["HOME"], "proj")
os.makedirs(repo, exist_ok=True)
subprocess.run(["git", "init", "-q", repo], check=True)
subprocess.run(["git", "-C", repo, "remote", "add", "origin", "git@github.com:acme/proj.git"], check=True)
c = S.connect()
n = [0]
def ev(session, project, tokens, ts):
    n[0] += 1
    c.execute("INSERT INTO usage_events (event_id, occurred_at, source, provider, model, harness, session_id, project, input_tokens, output_tokens, cache_read_tokens, cache_write_tokens, quality) VALUES (?,?,?,?,?,?,?,?,?,0,0,0,?)",
              (f"claude:e{n[0]}", ts, "claude-transcript", "anthropic", "claude-opus-5-5", "claude-code", session, project, tokens, "reported"))
def link(session, project, role, issue, pr):
    c.execute("INSERT INTO attribution_links (session_id, project, task_id, role, issue, pr, level, method, evidence, ts) VALUES (?,?,?,?,?,?,?,?,?,?)",
              (session, project, None, role, issue, pr, "inferred", "command", "x", "2026-12-01T00:00:00Z"))
cols = {r[1] for r in c.execute("PRAGMA table_info(pr_outcomes)")}
def out(pr, issue, state, merged, reviews, blockers):
    if "title" not in cols:   # el schema anterior a la migración 7: sin título ni reviews, y sin PRs abiertos
        if state != "open":
            c.execute("INSERT INTO pr_outcomes (project, pr, issue, state, merged_at, fetched_at) VALUES (?,?,?,?,?,?)",
                      ("proj", pr, issue, state, merged, "2026-12-01T00:00:00Z"))
        return
    c.execute("INSERT INTO pr_outcomes (project, pr, issue, state, merged_at, fetched_at, title, created_at, reviews, blockers) VALUES (?,?,?,?,?,?,?,?,?,?)",
              ("proj", pr, issue, state, merged, "2026-12-01T00:00:00Z", f"PR {pr}", "2026-11-20T00:00:00Z", reviews, blockers))
with c:
    ev("aaaaaaaa-A", "proj#1", 1000000, "2026-11-20T12:00:00.000Z"); link("aaaaaaaa-A", "proj#1", "implement", 1, None)
    ev("bbbbbbbb-B", "proj#1", 500000, "2026-11-21T12:00:00.000Z"); link("bbbbbbbb-B", "proj#1", "review", None, 10)
    ev("cccccccc-C", "proj#2", 250000, "2026-11-23T12:00:00.000Z"); link("cccccccc-C", "proj#2", "implement", 2, None)
    ev("dddddddd-D", "proj#2", 250000, "2026-11-23T13:00:00.000Z"); link("dddddddd-D", "proj#2", "review", None, 11)
    ev("eeeeeeee-E", "proj#2", 500000, "2026-11-24T12:00:00.000Z"); link("eeeeeeee-E", "proj#2", "review", None, 12)
    ev("ffffffff-F", "proj#3", 100000, "2026-11-27T12:00:00.000Z"); link("ffffffff-F", "proj#3", "review", None, 14)
    out(10, 1, "merged", "2026-11-22T00:00:00Z", 2, "[1, null]")
    out(11, 2, "closed", None, 1, "[0]")
    out(12, 2, "merged", "2026-11-25T00:00:00Z", 1, "[0]")
    out(13, None, "merged", "2026-11-26T00:00:00Z", 0, "[]")
    out(14, None, "open", None, 0, "[]")
os.makedirs(os.path.join(os.environ["BK_VAULT"], "agents", "data"), exist_ok=True)
os.makedirs(os.path.join(os.environ["BK_VAULT"], "agents", "lessons"), exist_ok=True)
PY
# j.py <programa> <expr> -- args: corre bk o insights.py y muestra un valor del JSON ("nojson" si no es JSON)
#   .a.b[0].c   un valor      KEY:f1,f2   las filas de la lista KEY, "f1|f2" separadas por ";"
cat >"$TMP/j.py" <<'PY'
import json, os, re, subprocess, sys
prog, expr = sys.argv[1], sys.argv[2]
args = sys.argv[sys.argv.index("--") + 1:]
cmd = [os.path.join(os.environ["ROOT"], "bin", "bk")] if prog == "bk" else [sys.executable, os.path.join(os.environ["ROOT"], "lib", "insights.py")]
r = subprocess.run(cmd + args, capture_output=True, text=True)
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
    else:
        key, fields = expr.split(":")
        print(";".join("|".join(fmt(row.get(f)) for f in fields.split(",")) for row in j[key]))
except Exception:
    print("nojson")
PY
# rc.py -- args: el estado de salida de insights.py y si falló con un traceback
cat >"$TMP/rc.py" <<'PY'
import os, subprocess, sys
args = sys.argv[sys.argv.index("--") + 1:]
r = subprocess.run([sys.executable, os.path.join(os.environ["ROOT"], "lib", "insights.py")] + args, capture_output=True, text=True)
print(f"rc={r.returncode} traceback={'si' if 'Traceback' in r.stderr else 'no'}")
PY
# db.py <consulta>: lo que devuelve el SELECT sobre el store, columnas con "|" y filas con ";"
cat >"$TMP/db.py" <<'PY'
import os, sys
sys.path.insert(0, os.path.join(os.environ["ROOT"], "lib"))
import sqlite3
import insights_store as S
c = S.connect()
try:
    print(";".join("|".join(str(v) for v in r) for r in c.execute(sys.argv[1])))
except sqlite3.OperationalError as ex:
    print(f"error: {ex}")
PY
scen() {
  export HOME="$TMP/$1/home" XDG_STATE_HOME="$TMP/$1/state" BK_VAULT="$TMP/$1/vault" FAKE_GH_LOG="$TMP/$1/gh.log"
  unset FAKE_GH_JSON
  mkdir -p "$HOME" "$XDG_STATE_HOME" "$BK_VAULT"; : >"$FAKE_GH_LOG"
}
EFF=(efficiency --unit pr --json --no-ingest)
I() { tap_run out 0 python3 "$TMP/j.py" ins "$@"; }

# ---- 1. efficiency lee los PRs de pr_outcomes, sin gh ----
scen u1
tap_run out 0 python3 "$TMP/gen.py"
I "prs:pr,state,tokens,cost,title" -- "${EFF[@]}"
[ "$out" = "10|MERGED|1500000|6.0|PR 10;12|MERGED|1000000|4.0|PR 12;14|OPEN|100000|0.4|PR 14" ]; tap_check $? "efficiency lee los PRs de pr_outcomes (con gh caído): una fila por unidad, con su título y los PRs abiertos" "got '$out'"
I "prs:pr,prs,rework_prs,rework_cost" -- "${EFF[@]}"
[ "$out" = "10|[10]|0|0.0;12|[11, 12]|1|1.0;14|[14]|0|0.0" ]; tap_check $? "efficiency: la fila va al último PR mergeado del issue y el cerrado sin merge es retrabajo (como en compare)" "got '$out'"
I "prs:pr,reviews,blockers,blockers_unparsed" -- "${EFF[@]}"
[ "$out" = "10|2|1|1;12|2|0|0;14|0|0|0" ]; tap_check $? "efficiency: reviews y bloqueantes de cada PR salen de pr_outcomes" "got '$out'"
I ".coverage.merged_without_consumption" -- "${EFF[@]}"
[ "$out" = "1" ]; tap_check $? "efficiency: un PR mergeado sin issue es su propia unidad (el 13, sin sesiones)" "got '$out'"
I ".accepted.n" -- "${EFF[@]}"
[ "$out" = "2" ]; tap_check $? "efficiency: n de mergeados con consumo" "got '$out'"
I ".after.n" -- compare --before 2026-11-01..2026-11-20 --after 2026-11-21..2026-11-30 --json --no-ingest
[ "$out" = "2" ]; tap_check $? "compare cuenta las mismas dos unidades mergeadas con consumo que efficiency" "got '$out'"
I ".after.tokens_total" -- compare --before 2026-11-01..2026-11-20 --after 2026-11-21..2026-11-30 --json --no-ingest
[ "$out" = "2500000" ]; tap_check $? "compare suma los mismos tokens por unidad que efficiency (1.500.000 + 1.000.000)" "got '$out'"
[ ! -e "$HOME/.cache/bk/metrics.json" ]; tap_check $? "efficiency ya no crea la caché de gh de ~/.cache/bk/metrics.json" "existe"

I "prs:pr" -- "${EFF[@]}" --project otro
[ "$out" = "" ]; tap_check $? "efficiency --project de otro proyecto no lista los PRs de los demás proyectos del store" "got '$out'"
I ".coverage.merged_without_consumption" -- "${EFF[@]}" --project otro
[ "$out" = "0" ]; tap_check $? "efficiency --project de otro proyecto no cuenta sus PRs mergeados sin consumo" "got '$out'"

# ---- 2. --repo: el nombre del repo de GitHub, con el mismo sentido en las dos consultas ----
I "prs:pr" -- "${EFF[@]}" --repo proj
[ "$out" = "10;12;14" ]; tap_check $? "efficiency --repo con el nombre del repo" "got '$out'"
I "prs:pr" -- "${EFF[@]}" --repo acme/proj
[ "$out" = "10;12;14" ]; tap_check $? "efficiency --repo con owner/repo" "got '$out'"
I "prs:pr" -- "${EFF[@]}" --repo otro
[ "$out" = "" ]; tap_check $? "efficiency --repo de otro repo no trae PRs" "got '$out'"
I ".after.n" -- compare --before 2026-11-01..2026-11-20 --after 2026-11-21..2026-11-30 --json --no-ingest --repo acme/proj
[ "$out" = "2" ]; tap_check $? "compare --repo con owner/repo filtra por ese repo, como efficiency" "got '$out'"
I ".after.n" -- compare --before 2026-11-01..2026-11-20 --after 2026-11-21..2026-11-30 --json --no-ingest --repo proj
[ "$out" = "2" ]; tap_check $? "compare --repo con el nombre del repo filtra por ese repo, como efficiency" "got '$out'"
I ".after.n" -- compare --before 2026-11-01..2026-11-20 --after 2026-11-21..2026-11-30 --json --no-ingest --repo otro
[ "$out" = "0" ]; tap_check $? "compare --repo de otro repo no trae PRs" "got '$out'"
tap_run out 0 python3 "$TMP/rc.py" -- compare --before 2026-11-01..2026-11-20 --after 2026-11-21..2026-11-30 --no-ingest --repo proj --project otro
[ "$out" = "rc=2 traceback=no" ]; tap_check $? "compare --repo con un --project distinto es un error de uso" "got '$out'"

# ---- 3. --refresh: las dos consultas traen los PRs de gh a pr_outcomes ----
cat >"$TMP/gh.json" <<'JSON'
[{"number": 30, "title": "uno", "state": "MERGED", "createdAt": "2026-11-20T00:00:00Z", "mergedAt": "2026-11-22T00:00:00Z",
  "closingIssuesReferences": [{"number": 3}],
  "reviews": [{"state": "COMMENTED", "body": "## Bloqueantes\n\n1. algo\n2. otro\n"}, {"state": "PENDING", "body": ""}]},
 {"number": 31, "title": "dos", "state": "OPEN", "createdAt": "2026-11-23T00:00:00Z", "mergedAt": null,
  "closingIssuesReferences": [], "reviews": []},
 {"number": 32, "title": "tres", "state": "CLOSED", "createdAt": "2026-11-24T00:00:00Z", "mergedAt": null,
  "closingIssuesReferences": [{"number": 3}], "reviews": [{"state": "COMMENTED", "body": "x"}]}]
JSON
scen u2
tap_run out 0 python3 "$TMP/gen.py"
export FAKE_GH_JSON="$TMP/gh.json"
I "prs:pr" -- "${EFF[@]}" --refresh --repo acme/proj
tap_run out 0 python3 "$TMP/db.py" "SELECT pr, state, title, reviews FROM pr_outcomes WHERE pr >= 30 ORDER BY pr"
[ "$out" = "30|merged|uno|1;31|open|dos|0;32|closed|tres|1" ]; tap_check $? "efficiency --refresh trae de gh los PRs mergeados, abiertos y cerrados con su título y sus reviews" "got '$out'"
tap_run out 0 python3 "$TMP/db.py" "SELECT blockers FROM pr_outcomes WHERE pr = 30"
[ "$out" = "[2]" ]; tap_check $? "efficiency --refresh guarda los bloqueantes de cada review publicada (una por ronda)" "got '$out'"
[ ! -e "$HOME/.cache/bk/metrics.json" ]; tap_check $? "efficiency --refresh no crea la caché de gh de metrics.py" "existe"
ghlog=$(cat "$FAKE_GH_LOG")
[[ "$ghlog" == *"--repo acme/proj"* ]]; tap_check $? "efficiency --refresh --repo owner/repo le pide a gh los PRs de ese repo" "got '$ghlog'"
scen u3
tap_run out 0 python3 "$TMP/gen.py"
I "prs:pr" -- "${EFF[@]}" --refresh --repo proj
ghlog=$(cat "$FAKE_GH_LOG")
[[ "$ghlog" == *"--repo acme/proj"* ]]; tap_check $? "efficiency --refresh --repo con el nombre del repo lo resuelve a owner/repo por el remoto del proyecto" "got '$ghlog'"
scen u4
tap_run out 0 python3 "$TMP/gen.py"
I "prs:pr" -- compare --before 2026-11-01..2026-11-20 --after 2026-11-21..2026-11-30 --json --no-ingest --refresh --repo proj
ghlog=$(cat "$FAKE_GH_LOG")
[[ "$ghlog" == *"--repo acme/proj"* ]]; tap_check $? "compare --refresh --repo con el nombre del repo lo resuelve a owner/repo, como efficiency" "got '$ghlog'"
scen u5
tap_run out 0 python3 "$TMP/gen.py"
I "prs:pr" -- "${EFF[@]}" --refresh
ghlog=$(cat "$FAKE_GH_LOG")
[[ "$ghlog" == *"--repo acme/proj"* ]]; tap_check $? "efficiency --refresh sin --repo trae los PRs de los proyectos del store" "got '$ghlog'"
scen u6
tap_run out 0 python3 "$TMP/gen.py"
I "prs:pr" -- compare --before 2026-11-01..2026-11-20 --after 2026-11-21..2026-11-30 --json --no-ingest --refresh
ghlog=$(cat "$FAKE_GH_LOG")
[[ "$ghlog" == *"--repo acme/proj"* ]]; tap_check $? "compare --refresh sin --repo trae los PRs de los proyectos del store, como efficiency" "got '$ghlog'"
unset FAKE_GH_JSON

# ---- 4. migración 7: pr_outcomes con el título, las reviews y los PRs abiertos ----
cat >"$TMP/mig.py" <<'PY'
import os, sys
sys.path.insert(0, os.path.join(os.environ["ROOT"], "lib"))
import insights_store as S
all_migrations = S.MIGRATIONS
S.MIGRATIONS = [m for m in all_migrations if m[0] <= 6]
c = S.connect()
c.execute("INSERT INTO pr_outcomes (project, pr, issue, state, merged_at, fetched_at) VALUES ('p', 5, 50, 'merged', '2026-11-01T00:00:00Z', 'x')")
c.commit()
c.close()
S.MIGRATIONS = all_migrations
import sqlite3
c = S.connect()
try:
    print(";".join("|".join(str(v) for v in r) for r in c.execute("SELECT project, pr, issue, state, merged_at, title, reviews, blockers FROM pr_outcomes")))
    c.execute("INSERT INTO pr_outcomes (project, pr, state, fetched_at) VALUES ('p', 6, 'open', 'x')")
except sqlite3.Error as ex:
    print(f"error: {ex}")
print(c.execute("SELECT MAX(version) FROM schema_version").fetchone()[0])
PY
scen u7
tap_run out 0 python3 "$TMP/mig.py"
[ "$out" = "$(printf 'p|5|50|merged|2026-11-01T00:00:00Z|None|None|None\n7')" ]; tap_check $? "migración 7: conserva las filas de pr_outcomes, agrega título, reviews y bloqueantes y deja pasar el estado open" "got '$out'"

tap_done
