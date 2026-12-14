#!/usr/bin/env bash
# shellcheck disable=SC2154,SC2319  # tap_run asigna por nombre las variables que se leen después (out); tap_check recibe $? de la aserción inmediata
# bk insights efficiency --unit pr y bk metrics como su alias (#128, ADR-004 decisiones 1 y 5).
# Todo va a HOME, XDG_STATE_HOME y BK_VAULT temporales; `gh` es un falso en el PATH que devuelve un JSON de PRs, y el repo
# del proyecto es un git de la carpeta temporal con un remoto de GitHub inventado. El store se arma acá con eventos redondos.
set -u
HERE="$(cd "$(dirname "$0")" && pwd)"; ROOT="$(dirname "$HERE")"
TMP=$(cd "$(mktemp -d)" && pwd -P)
cleanup() { rm -rf "$TMP"; }
# shellcheck disable=SC1091  # tap.sh se carga en tiempo de ejecución
. "$ROOT/scripts/agents/tap.sh"
tap_begin "tests/test_insights_efficiency.sh"
tap_at_exit cleanup

unset TMUX TMUX_PANE BK_ACCOUNT BK_BACKEND BK_TASK_DIR CODEX_HOME
export BK_BACKEND=tmux   # su backend, no el de por defecto (lib/checks.sh corre con BK_TEST_STRICT=1, #150)
export PYTHONPYCACHEPREFIX="$TMP/pycache" TZ=America/Argentina/Buenos_Aires ROOT

# gh falso: `gh pr list …` imprime el JSON de $GH_PRS (lo que `gh pr list --json …` devolvería)
mkdir -p "$TMP/fakebin"
cat >"$TMP/fakebin/gh" <<'SH'
#!/bin/sh
cat "$GH_PRS"
SH
chmod +x "$TMP/fakebin/gh"
export PATH="$TMP/fakebin:$PATH"

# gen.py <escenario> <few|many|n19>: el store, los PRs, el vault y el repo.
#   few:  opus a 4 USD por millón de entrada, así 250.000 tokens de entrada son 1,00 USD.
#     sA implementer issue 1 (1.000.000)   sB review pr 10 (500.000)             => PR 10 (issue 1): 1.500.000 tokens, 6,00
#     sC implementer issue 2 (250.000)     sD review pr 11 cerrado (250.000)     => PR 12 (issue 2, PRs 11 y 12): 1.000.000, 4,00
#     sE review pr 12 (500.000)            sF issue 99 sin PR (100.000)          => atribuido sin PR 100.000, 0,40
#     sU unattributed (100.000) y un evento de backfill sin sesión (100.000)     => sin atribuir 200.000, 0,80
#   many/n19: 25 / 19 PRs mergeados, cada uno con una sesión de (k+1) * 250.000 tokens: de 1,00 a 25,00 USD.
cat >"$TMP/gen.py" <<'PY'
import json, os, subprocess, sys
sys.path.insert(0, os.path.join(os.environ["ROOT"], "lib"))
import insights_store as S
home, kind = os.environ["HOME"], sys.argv[1]
repo = os.path.join(home, "proj")
os.makedirs(repo, exist_ok=True)
subprocess.run(["git", "init", "-q", repo], check=True)
slug = "acme/other" if kind == "folder" else "acme/proj"   # folder: la carpeta ~/proj no se llama como el repo de GitHub
subprocess.run(["git", "-C", repo, "remote", "add", "origin", f"git@github.com:{slug}.git"], check=True)
os.makedirs(os.path.join(os.environ["BK_VAULT"], "agents", "data"), exist_ok=True)
os.makedirs(os.path.join(os.environ["BK_VAULT"], "agents", "lessons"), exist_ok=True)
c = S.connect()
n = [0]
def ev(session, project, tokens, ts, model="claude-opus-5-5", quality="reported"):
    n[0] += 1
    c.execute("INSERT INTO usage_events (event_id, occurred_at, source, provider, model, harness, session_id, project, input_tokens, output_tokens, cache_read_tokens, cache_write_tokens, quality) VALUES (?,?,?,?,?,?,?,?,?,0,0,0,?)",
              (f"claude:e{n[0]}", ts, "claude-transcript", "anthropic", model, "claude-code", session, project, tokens, quality))
def link(session, project, role, issue, pr, level="inferred"):
    c.execute("INSERT INTO attribution_links (session_id, project, task_id, role, issue, pr, level, method, evidence, ts) VALUES (?,?,?,?,?,?,?,?,?,?)",
              (session, project, None, role, issue, pr, level, "command", "x", "2026-12-01T00:00:00Z"))
def pr(number, issue, state, merged, reviews):
    return {"number": number, "title": f"PR {number}", "headRefName": f"claude/{issue}-x" if issue else "otra",
            "state": state, "createdAt": "2026-11-20T00:00:00Z", "mergedAt": merged,
            "closingIssuesReferences": [{"number": issue}] if issue else [],
            "reviews": [{"state": "COMMENTED", "body": ""} for _ in range(reviews)]}
prs = []
events = []
with c:
    if kind in ("few", "mwc"):
        ev("aaaaaaaa-A", "proj#1", 1000000, "2026-11-20T12:00:00.000Z"); link("aaaaaaaa-A", "proj#1", "implement", 1, None)
        ev("bbbbbbbb-B", "proj#1", 500000, "2026-11-21T12:00:00.000Z"); link("bbbbbbbb-B", "proj#1", "review", None, 10)
        ev("cccccccc-C", "proj#2", 250000, "2026-11-23T12:00:00.000Z"); link("cccccccc-C", "proj#2", "implement", 2, None)
        ev("dddddddd-D", "proj#2", 250000, "2026-11-23T13:00:00.000Z"); link("dddddddd-D", "proj#2", "review", None, 11)
        ev("eeeeeeee-E", "proj#2", 500000, "2026-11-24T12:00:00.000Z"); link("eeeeeeee-E", "proj#2", "review", None, 12)
        ev("ffffffff-F", "proj#99", 100000, "2026-11-25T12:00:00.000Z"); link("ffffffff-F", "proj#99", "implement", 99, None)
        ev("uuuuuuuu-U", "proj", 100000, "2026-11-25T13:00:00.000Z"); link("uuuuuuuu-U", "proj", None, None, None, "unattributed")
        ev(None, "proj", 100000, "2026-11-10T12:00:00.000Z", quality="backfill")
        prs = [pr(10, 1, "MERGED", "2026-11-22T00:00:00Z", 2), pr(11, 2, "CLOSED", None, 1), pr(12, 2, "MERGED", "2026-11-25T00:00:00Z", 1)]
        if kind == "mwc":
            # mergeados sin sesiones: el 20 es anterior al primer evento del store (backfill del 11-10); 21, 22 y 23 no
            prs += [pr(20, 20, "MERGED", "2026-11-05T00:00:00Z", 1), pr(21, 21, "MERGED", "2026-11-30T00:00:00Z", 1),
                    pr(22, 22, "MERGED", "2026-11-26T00:00:00Z", 1), pr(23, 23, "MERGED", "2026-11-12T00:00:00Z", 1)]
        events = [{"session": "aaaaaaaa", "type": "interrupt", "detail": "a", "project": "proj"},
                  {"session": "aaaaaaaa", "type": "user_correction", "detail": "b", "project": "proj"},
                  {"session": "dddddddd", "type": "interrupt", "detail": "c", "project": "proj"},
                  {"session": "zzzzzzzz", "type": "interrupt", "detail": "de otra sesión", "project": "proj"},
                  {"session": "x", "type": "contract_blockers", "detail": "issue 2: 1 bloqueante", "project": "proj"}]
        open(os.path.join(os.environ["BK_VAULT"], "agents", "lessons", "una-leccion.md"), "w").write(
            "---\nstatus: accepted\naccepted: 2026-11-22\n---\ncuerpo\n")
    elif kind == "folder":
        ev("aaaaaaaa-A", "proj#1", 1000000, "2026-11-20T12:00:00.000Z"); link("aaaaaaaa-A", "proj#1", "implement", 1, None)
        prs = [pr(10, 1, "MERGED", "2026-11-22T00:00:00Z", 1)]
    elif kind == "fresh":
        prs = [pr(10, 1, "MERGED", "2026-11-22T00:00:00Z", 1)]   # el store arranca vacío: la sesión entra por la ingesta
    elif kind == "lessons":
        # 80 y 81 empiezan antes de la lección (11-22): opus a 4,00 y Codex sin tarifa; 82 empieza después, 1,00
        for k, (model, tokens, ts) in enumerate([("claude-opus-5-5", 1000000, "2026-11-20T12:00:00.000Z"),
                                                 ("gpt-6.2-sol", 1000000, "2026-11-21T12:00:00.000Z"),
                                                 ("claude-opus-5-5", 250000, "2026-11-23T12:00:00.000Z")]):
            s = f"l{k:07d}-X"
            ev(s, f"proj#{80 + k}", tokens, ts, model=model)
            link(s, f"proj#{80 + k}", "implement", 80 + k, None)
            prs.append(pr(800 + k, 80 + k, "MERGED", "2026-11-26T00:00:00Z", 1))
        open(os.path.join(os.environ["BK_VAULT"], "agents", "lessons", "una-leccion.md"), "w").write(
            "---\nstatus: accepted\naccepted: 2026-11-22\n---\ncuerpo\n")
    elif kind == "lessons_nd":
        # antes de la lección (11-22): un PR a 4,00; después: dos PRs solo de Codex, sin tarifa
        for k, (model, ts) in enumerate([("claude-opus-5-5", "2026-11-20T12:00:00.000Z"), ("gpt-6.2-sol", "2026-11-23T12:00:00.000Z"),
                                         ("gpt-6.2-sol", "2026-11-24T12:00:00.000Z")]):
            s = f"m{k:07d}-X"
            ev(s, f"proj#{60 + k}", 1000000, ts, model=model)
            link(s, f"proj#{60 + k}", "implement", 60 + k, None)
            prs.append(pr(600 + k, 60 + k, "MERGED", "2026-11-26T00:00:00Z", 1))
        open(os.path.join(os.environ["BK_VAULT"], "agents", "lessons", "una-leccion.md"), "w").write(
            "---\nstatus: accepted\naccepted: 2026-11-22\n---\ncuerpo\n")
    elif kind == "nd":
        # 700: solo Codex sin tarifa; 701 y 702: opus un día antes y el día de una tarifa nueva (4 -> 6 USD por millón)
        c.execute("INSERT INTO model_prices (provider, model, category, usd_per_million, valid_from, source) VALUES ('anthropic','claude-opus-5-5','input',6.0,'2026-12-01','test')")
        for k, (model, ts) in enumerate([("gpt-6.2-sol", "2026-11-29T12:00:00.000Z"), ("claude-opus-5-5", "2026-11-30T12:00:00.000Z"), ("claude-opus-5-5", "2026-12-01T12:00:00.000Z")]):
            s = f"n{k:07d}-X"
            ev(s, f"proj#{70 + k}", 1000000, ts, model=model)
            link(s, f"proj#{70 + k}", "implement", 70 + k, None)
            prs.append(pr(700 + k, 70 + k, "MERGED", "2026-12-02T00:00:00Z", 1))
    else:
        total = 25 if kind == "many" else 19
        for k in range(total):
            s = f"s{k:07d}-X"
            ev(s, f"proj#{100 + k}", (k + 1) * 250000, f"2026-11-{1 + k % 28:02d}T12:00:00.000Z")
            link(s, f"proj#{100 + k}", "implement", 100 + k, None)
            prs.append(pr(500 + k, 100 + k, "MERGED", "2026-11-30T00:00:00Z", 1))
# los PRs en pr_outcomes (de donde los lee efficiency, #136) y el mismo JSON en el gh falso, que sirve a --refresh
with c:
    for p in prs:
        state = {"MERGED": "merged", "CLOSED": "closed", "OPEN": "open"}[p["state"]]
        issues = [i["number"] for i in p["closingIssuesReferences"]]
        c.execute("INSERT INTO pr_outcomes (project, pr, issue, state, merged_at, fetched_at, title, created_at, reviews, blockers) VALUES (?,?,?,?,?,?,?,?,?,?)",
                  ("proj", p["number"], issues[0] if issues else None, state, p["mergedAt"], "2026-12-01T00:00:00Z", p["title"], p["createdAt"],
                   len(p["reviews"]), json.dumps([None] * len(p["reviews"]))))
open(os.environ["GH_PRS"], "w").write(json.dumps(prs))
open(os.path.join(os.environ["BK_VAULT"], "agents", "data", "events-test.jsonl"), "w").write("".join(json.dumps(e) + "\n" for e in events))
PY
# nd5.py: pasa 5 de los 25 PRs de `many` a Codex sin tarifa (los de menor costo: sus tokens quedan, su costo pasa a N/D)
cat >"$TMP/nd5.py" <<'PY'
import os, sys
sys.path.insert(0, os.path.join(os.environ["ROOT"], "lib"))
import insights_store as S
c = S.connect()
with c:
    c.execute("UPDATE usage_events SET model = 'gpt-6.2-sol' WHERE session_id IN (SELECT session_id FROM usage_events ORDER BY input_tokens LIMIT 5)")
PY
# late.py: un evento más de la sesión A, del 11-26: con --since 2026-11-25 es lo único de ella dentro de la ventana
cat >"$TMP/late.py" <<'PY'
import os, sys
sys.path.insert(0, os.path.join(os.environ["ROOT"], "lib"))
import insights_store as S
c = S.connect()
with c:
    c.execute("INSERT INTO usage_events (event_id, occurred_at, source, provider, model, harness, session_id, project, input_tokens, output_tokens, cache_read_tokens, cache_write_tokens, quality) VALUES ('claude:late', '2026-11-26T12:00:00.000Z', 'claude-transcript', 'anthropic', 'claude-opus-5-5', 'claude-code', 'aaaaaaaa-A', 'proj#1', 1000, 0, 0, 0, 'reported')")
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
# t.py <programa> -- args: el texto que imprime
cat >"$TMP/t.py" <<'PY'
import os, subprocess, sys
prog = sys.argv[1]
args = sys.argv[sys.argv.index("--") + 1:]
cmd = [os.path.join(os.environ["ROOT"], "bin", "bk")] if prog == "bk" else [sys.executable, os.path.join(os.environ["ROOT"], "lib", "insights.py")]
r = subprocess.run(cmd + args, capture_output=True, text=True)
print(f"rc={r.returncode}")
print(r.stdout)
PY
scen() {
  export HOME="$TMP/$1/home" XDG_STATE_HOME="$TMP/$1/state" BK_VAULT="$TMP/$1/vault" GH_PRS="$TMP/$1/prs.json"
  mkdir -p "$HOME" "$XDG_STATE_HOME" "$BK_VAULT"
}
EFF=(efficiency --unit pr --json --no-ingest)
I() { tap_run out 0 python3 "$TMP/j.py" ins "$@"; }
B() { tap_run out 0 python3 "$TMP/j.py" bk "$@"; }

# ---- 1. un issue de varios PRs, un PR cerrado sin merge y sesiones sin atribuir ----
scen s1
tap_run out 0 python3 "$TMP/gen.py" few
I "prs:pr,tokens,cost,state" -- "${EFF[@]}"
[ "$out" = "10|1500000|6.0|MERGED;12|1000000|4.0|MERGED" ]; tap_check $? "efficiency: una fila por PR mergeado con tokens y costo del store; el issue de dos PRs suma los dos en el último mergeado" "got '$out'"
I "prs:pr,prs,rework_prs,rework_cost" -- "${EFF[@]}"
[ "$out" = "10|[10]|0|0.0;12|[11, 12]|1|1.0" ]; tap_check $? "efficiency: el PR cerrado sin merge del issue cuenta como retrabajo (cuántos y cuánto costó)" "got '$out'"
I "prs:pr,reviews,rev_sessions,impl_sessions" -- "${EFF[@]}"
[ "$out" = "10|2|1|1;12|2|2|1" ]; tap_check $? "efficiency: rondas = reviews de gh de todos los PRs del issue y sesiones de review" "got '$out'"
I "prs:pr,deviations" -- "${EFF[@]}"
[ "$out" = "10|2;12|2" ]; tap_check $? "efficiency: desvíos de bk learn por sesión del PR y los contract_ del issue, no los de otra sesión" "got '$out'"
I ".coverage.unattributed" -- "${EFF[@]}"
[ "$out" = '{"cost_usd": 0.8, "tokens": 200000}' ]; tap_check $? "efficiency: el consumo sin atribuir (sesión unattributed y backfill sin sesión) se muestra con tokens y costo" "got '$out'"
I ".coverage.no_pr" -- "${EFF[@]}"
[ "$out" = '{"cost_usd": 0.4, "tokens": 100000}' ]; tap_check $? "efficiency: lo atribuido a un issue sin PR se muestra aparte" "got '$out'"
I ".coverage.attributed_pct" -- "${EFF[@]}"
[ "$out" = "89.3" ]; tap_check $? "efficiency: cobertura = tokens atribuidos a PRs sobre los del store" "got '$out'"
I ".lessons[0]" -- "${EFF[@]}"
[ "${out#*\"day\": \"2026-11-22\"}" != "$out" ]; tap_check $? "efficiency: sigue el efecto de las lecciones aceptadas, por fecha" "got '$out'"
I ".lessons[0].antes.prs" -- "${EFF[@]}"
[ "$out" = "1" ]; tap_check $? "efficiency: lecciones, PRs empezados antes de aceptarla" "got '$out'"
I ".lessons[0].después.prs" -- "${EFF[@]}"
[ "$out" = "1" ]; tap_check $? "efficiency: lecciones, PRs empezados después de aceptarla" "got '$out'"

# ---- 2. p50 y p90 solo con n >= 20 ----
I ".accepted" -- "${EFF[@]}"
[ "$out" = '{"n": 2}' ]; tap_check $? "con menos de 20 PRs mergeados solo sale n" "got '$out'"
scen s2
tap_run out 0 python3 "$TMP/gen.py" n19
I ".accepted" -- "${EFF[@]}"
[ "$out" = '{"n": 19}' ]; tap_check $? "con 19 mergeados todavía no hay p50 ni p90" "got '$out'"
scen s3
tap_run out 0 python3 "$TMP/gen.py" many
I ".accepted" -- "${EFF[@]}"
[ "$out" = '{"n": 25, "p50_cost": 13.0, "p50_tokens": 3250000, "p90_cost": 23.0, "p90_tokens": 5750000}' ]; tap_check $? "con 25 mergeados salen p50 y p90 (rango más cercano) de costo y de tokens" "got '$out'"
tap_run out 0 python3 "$TMP/t.py" ins -- efficiency --unit pr --no-ingest
r=0; printf '%s\n' "$out" | grep -q "p50" || r=1
tap_check $r "efficiency en texto con n >= 20: muestra p50"
scen s1
tap_run out 0 python3 "$TMP/t.py" ins -- efficiency --unit pr --no-ingest
r=0; printf '%s\n' "$out" | grep -q "p50" && r=1
tap_check $r "efficiency en texto con n < 20: no muestra p50"
r=0; printf '%s\n' "$out" | grep -q "n 2" || r=1
tap_check $r "efficiency en texto: muestra n"
r=0; printf '%s\n' "$out" | grep -q "cobertura" || r=1
tap_check $r "efficiency en texto: muestra la cobertura"
r=0; printf '%s\n' "$out" | grep -q "sin atribuir" || r=1
tap_check $r "efficiency en texto: muestra el consumo sin atribuir"

# ---- 2b. sin tarifa es N/D, nunca 0, y el precio es el del día del evento ----
scen s4
tap_run out 0 python3 "$TMP/gen.py" nd
I "prs:pr,cost,tokens,unpriced_tokens" -- "${EFF[@]}"
[ "$out" = "700|None|1000000|1000000;701|4.0|1000000|0;702|6.0|1000000|0" ]; tap_check $? "un PR sin tarifa tiene costo N/D (null), no 0, y el costo de cada PR usa el precio del día de su evento" "got '$out'"
tap_run out 0 python3 "$TMP/t.py" ins -- efficiency --unit pr --no-ingest
r=0; printf '%s\n' "$out" | grep -E "^proj +700 " | grep -q "N/D" || r=1
tap_check $r "efficiency en texto: el PR sin tarifa dice N/D"
c=$(printf '%s\n' "$out" | awk '$2 == 700 {print $4}')
[ "$c" = "N/D" ]; tap_check $? "efficiency en texto: el costo del PR sin tarifa es N/D, no 0" "got '$c'"

# ---- 2c. los percentiles dejan afuera los PRs sin costo ----
scen s5
tap_run out 0 python3 "$TMP/gen.py" many
tap_run out 0 python3 "$TMP/nd5.py"
I ".accepted" -- "${EFF[@]}"
[ "$out" = '{"cost_excluded": 5, "n": 25, "p50_cost": 15.0, "p50_tokens": 3250000, "p90_cost": 23.0, "p90_tokens": 5750000}' ]; tap_check $? "p50 y p90 de costo se calculan sin los PRs sin tarifa y dicen cuántos dejaron afuera" "got '$out'"

# ---- 2d. el inicio del PR no depende de los filtros de fecha ----
scen s6
tap_run out 0 python3 "$TMP/gen.py" few
tap_run out 0 python3 "$TMP/late.py"
I ".lessons[0].antes.prs" -- efficiency --unit pr --json --no-ingest --since 2026-11-25
[ "$out" = "1" ]; tap_check $? "--since no cambia de qué lado de una lección cae un PR" "got '$out'"

# ---- 3. bk metrics es el alias, con las mismas opciones ----
scen s1
B "prs:pr,tokens,cost,reviews,deviations" -- metrics --json --no-ingest
[ "$out" = "10|1500000|6.0|2|2;12|1000000|4.0|2|2" ]; tap_check $? "bk metrics: las mismas filas (rondas y desvíos) que efficiency --unit pr" "got '$out'"
B ".lessons[0].day" -- metrics --json --no-ingest
[ "$out" = "2026-11-22" ]; tap_check $? "bk metrics --json: las lecciones siguen en el JSON" "got '$out'"
B "prs:pr" -- metrics --json --no-ingest --repo otro
[ "$out" = "" ]; tap_check $? "bk metrics --repo filtra por repo" "got '$out'"
B "prs:pr" -- metrics --json --no-ingest --repo proj --refresh
[ "$out" = "10;12" ]; tap_check $? "bk metrics --repo y --refresh se aceptan" "got '$out'"
tap_run out 0 python3 "$TMP/t.py" bk -- metrics --no-ingest
r=0; printf '%s\n' "$out" | grep -q "rondas" || r=1
tap_check $r "bk metrics en texto: la tabla con rondas, desvíos y bloqueantes"
r=0; printf '%s\n' "$out" | grep -q "bk learn effect" || r=1
tap_check $r "bk metrics en texto: sigue apuntando a bk learn effect"

# ---- 4. los tokens salen del store, no de los transcripts ----
mkdir -p "$HOME/.claude/projects/-x"
cat >"$HOME/.claude/projects/-x/t.jsonl" <<'JSON'
{"type":"assistant","sessionId":"zzzzzzzz-T","timestamp":"2026-11-26T12:00:00.000Z","cwd":"/x/proj","gitBranch":"claude/1-x","message":{"id":"m1","model":"claude-opus-5-5","usage":{"input_tokens":9000000,"output_tokens":0}}}
JSON
B "prs:pr,tokens" -- metrics --json --no-ingest
[ "$out" = "10|1500000;12|1000000" ]; tap_check $? "bk metrics: un transcript que no está en el store no suma tokens" "got '$out'"

# ---- 5. ayuda y uso ----
tap_run out 0 bash "$ROOT/bin/bk" --help
r=0; printf '%s\n' "$out" | grep -q "insights efficiency" || r=1
tap_check $r "bk --help documenta insights efficiency"
r=0; printf '%s\n' "$out" | grep -q "metrics.*insights efficiency\|alias" || r=1
tap_check $r "bk --help dice que metrics es el alias de efficiency"
tap_run out 0 python3 "$TMP/t.py" ins -- efficiency --unit issue --no-ingest
r=0; printf '%s\n' "$out" | grep -q "rc=2" || r=1
tap_check $r "efficiency con una unidad que no existe sale con 2"

# ---- 6. la ronda de revisión de #133 ----
# 6a. efficiency y bk metrics atribuyen después de ingerir: la sesión nueva sin vínculos aparece en la fila de su PR
fresh() {   # store vacío y un transcript nuevo de la rama claude/1-x, sin vínculos sembrados
  scen "$1"
  tap_run out 0 python3 "$TMP/gen.py" fresh
  mkdir -p "$HOME/.claude/projects/-x"
  printf '%s\n' "{\"type\":\"assistant\",\"sessionId\":\"ffffffff-N\",\"timestamp\":\"2026-11-21T12:00:00.000Z\",\"cwd\":\"$HOME/proj\",\"gitBranch\":\"claude/1-x\",\"message\":{\"id\":\"m1\",\"model\":\"claude-opus-5-5\",\"usage\":{\"input_tokens\":250000,\"output_tokens\":0}}}" >"$HOME/.claude/projects/-x/t.jsonl"
}
fresh s7
I "prs:pr,tokens,cost" -- efficiency --unit pr --json
[ "$out" = "10|250000|1.0" ]; tap_check $? "efficiency: ingiere y atribuye antes de consultar, así la sesión nueva sin vínculos sale en la fila de su PR" "got '$out'"
fresh s7b
B "prs:pr,tokens,cost" -- metrics --json
[ "$out" = "10|250000|1.0" ]; tap_check $? "bk metrics: ingiere y atribuye antes de consultar, así la sesión nueva sin vínculos sale en la fila de su PR" "got '$out'"
fresh s7c
I "prs:pr" -- efficiency --unit pr --json --no-ingest
[ "$out" = "" ]; tap_check $? "efficiency --no-ingest no ingiere ni atribuye" "got '$out'"
fresh s7d
I ".coverage.attributed_tokens" -- summary --json
[ "$out" = "0" ]; tap_check $? "summary ingiere pero no atribuye: la sesión sigue sin vínculo" "got '$out'"

# 6b. las lecciones no cuentan un PR sin tarifa como costo 0: lo dejan afuera del promedio y dicen cuántos
scen s8
tap_run out 0 python3 "$TMP/gen.py" lessons
I ".lessons[0].antes.costo" -- "${EFF[@]}"
[ "$out" = "4.0" ]; tap_check $? "lecciones: el promedio de costo deja afuera al PR sin tarifa (no lo cuenta como 0)" "got '$out'"
I ".lessons[0].antes.sin_costo" -- "${EFF[@]}"
[ "$out" = "1" ]; tap_check $? "lecciones: informa cuántos PRs quedaron afuera del promedio por no tener tarifa" "got '$out'"
I ".lessons[0].después.sin_costo" -- "${EFF[@]}"
[ "$out" = "0" ]; tap_check $? "lecciones: el lado sin PRs sin tarifa informa 0 afuera" "got '$out'"

scen s8b
tap_run out 0 python3 "$TMP/gen.py" lessons_nd
I ".lessons[0].antes.costo" -- "${EFF[@]}"
[ "$out" = "4.0" ]; tap_check $? "lecciones: el lado con tarifa conserva su promedio de costo" "got '$out'"
I ".lessons[0].después.costo" -- "${EFF[@]}"
[ "$out" = "None" ]; tap_check $? "lecciones: si ningún PR de un lado tiene tarifa el costo es N/D (null), no 0.0" "got '$out'"
I ".lessons[0].después.sin_costo" -- "${EFF[@]}"
[ "$out" = "2" ]; tap_check $? "lecciones: el lado sin ningún PR con tarifa informa los 2 que quedaron afuera" "got '$out'"

# 6c. --repo acepta el nombre del repo de GitHub y el de la carpeta
scen s9
tap_run out 0 python3 "$TMP/gen.py" folder
I "prs:pr" -- "${EFF[@]}" --repo other
[ "$out" = "10" ]; tap_check $? "--repo con el nombre del repo de GitHub aunque la carpeta se llame distinto" "got '$out'"
I "prs:pr" -- "${EFF[@]}" --repo proj
[ "$out" = "10" ]; tap_check $? "--repo con el nombre de la carpeta" "got '$out'"
B "prs:pr" -- metrics --json --no-ingest --repo other
[ "$out" = "10" ]; tap_check $? "bk metrics --repo con el nombre del repo de GitHub" "got '$out'"
I "prs:pr" -- "${EFF[@]}" --repo nada
[ "$out" = "" ]; tap_check $? "--repo con un nombre que no es ni carpeta ni repo no trae filas" "got '$out'"

# 6d. PRs mergeados sin consumo: respeta --since y no cuenta los anteriores al primer evento del store
scen s10
tap_run out 0 python3 "$TMP/gen.py" mwc
I ".coverage.merged_without_consumption" -- "${EFF[@]}"
[ "$out" = "3" ]; tap_check $? "mergeados sin consumo: no cuenta los anteriores al primer evento del store" "got '$out'"
I ".coverage.merged_without_consumption" -- "${EFF[@]}" --since 2026-11-25
[ "$out" = "2" ]; tap_check $? "mergeados sin consumo: con --since no cuenta los mergeados antes de la ventana" "got '$out'"
I ".coverage.merged_without_consumption" -- "${EFF[@]}" --until 2026-11-28
[ "$out" = "2" ]; tap_check $? "mergeados sin consumo: con --until no cuenta los mergeados después de la ventana" "got '$out'"
tap_run out 0 python3 "$TMP/t.py" ins -- efficiency --unit pr --no-ingest
r=0; printf '%s\n' "$out" | grep -q "issues mergeados sin consumo atribuido (una fila por issue)" || r=1
tap_check $r "efficiency en texto: el conteo sin consumo es por fila de issue, no «PRs» a secas"

# ---- 7. ronda de #138: la rama como respaldo, --repo sin carpeta, --repo y --project, avisos y exports viejos ----
export TMP
# gh7.py: un repo sin carpeta local en ~ (foo/bar) y el JSON de gh: el PR 30 no cierra ningún issue pero su rama es claude/9-x;
# el 31 cierra el 9; el 32 no tiene issue ni rama de issue. Los tres mergeados.
cat >"$TMP/gh7.py" <<'PY'
import json, os
def pr(n, head, closes):
    return {"number": n, "title": f"PR {n}", "headRefName": head, "state": "MERGED", "createdAt": "2026-11-20T00:00:00Z",
            "mergedAt": f"2026-11-2{n - 29}T00:00:00Z", "closingIssuesReferences": [{"number": c} for c in closes],
            "reviews": [{"state": "COMMENTED", "body": ""}]}
open(os.environ["GH_PRS"], "w").write(json.dumps([pr(30, "claude/9-x", []), pr(31, "claude/9-y", [9]), pr(32, "otra", [])]))
PY
# stale.py: un PR guardado antes de la migración 7 (reviews NULL) y el export de un store así, sin las columnas nuevas de los PRs
cat >"$TMP/stale.py" <<'PY'
import json, os, sys
sys.path.insert(0, os.path.join(os.environ["ROOT"], "lib"))
import insights_store as S
c = S.connect()
with c:
    c.execute("INSERT INTO pr_outcomes (project, pr, issue, state, merged_at, fetched_at) VALUES ('proj', 5, 50, 'merged', '2026-11-20T00:00:00Z', '2026-12-01T00:00:00Z')")
    c.execute("INSERT INTO usage_events (event_id, occurred_at, source, provider, model, harness, session_id, project, input_tokens, output_tokens, cache_read_tokens, cache_write_tokens, quality) VALUES ('claude:s1', '2026-11-19T12:00:00.000Z', 'claude-transcript', 'anthropic', 'claude-opus-5-5', 'claude-code', 'aaaaaaaa-A', 'proj#50', 1000, 0, 0, 0, 'reported')")
    c.execute("INSERT INTO attribution_links (session_id, project, task_id, role, issue, pr, level, method, evidence, ts) VALUES ('aaaaaaaa-A', 'proj#50', NULL, 'implement', 50, NULL, 'inferred', 'command', 'x', '2026-12-01T00:00:00Z')")
old = {"events": [], "attribution_links": [], "marks": [], "model_prices": [],
       "pr_outcomes": [{"project": "proj", "pr": 5, "issue": 50, "state": "merged", "merged_at": "2026-11-20T00:00:00Z", "fetched_at": "2026-12-01T00:00:00Z"}]}
json.dump(old, open(os.path.join(os.environ["TMP"], "old-export.json"), "w"))
PY
# err.py -- args: rc y el stderr de una consulta
cat >"$TMP/err.py" <<'PY'
import os, subprocess, sys
r = subprocess.run([sys.executable, os.path.join(os.environ["ROOT"], "lib", "insights.py")] + sys.argv[1:], capture_output=True, text=True)
print(f"rc={r.returncode}")
print(r.stderr)
PY
scen s13
tap_run out 0 python3 "$TMP/gh7.py"
tap_run out 0 python3 "$TMP/err.py" efficiency --unit pr --json --no-ingest --refresh --repo foo/bar
I ".coverage.merged_without_consumption" -- "${EFF[@]}" --repo foo/bar
[ "$out" = "2" ]; tap_check $? "un repo sin carpeta local: --refresh --repo foo/bar y efficiency --repo foo/bar ven los mismos PRs (y la rama une 30 y 31: 2 unidades, no 3)" "got '$out'"
I "pr_outcomes:issue" -- export --format json --no-ingest
[ "$out" = "9;9;None" ]; tap_check $? "--refresh: un PR sin Closes se une al issue de su rama (claude/9-x); sin rama de issue queda suelto" "got '$out'"
scen s14
tap_run out 0 python3 "$TMP/gh7.py"
tap_run out 0 python3 "$TMP/err.py" compare --before 2026-11-01..2026-11-14 --after 2026-11-15..2026-11-28 --json --no-ingest --refresh --repo foo/bar
I "pr_outcomes:issue" -- export --format json --no-ingest
[ "$out" = "9;9;None" ]; tap_check $? "compare --refresh guarda la misma unidad: el PR sin Closes con rama claude/9-x va al issue 9" "got '$out'"
tap_run out 0 python3 "$TMP/err.py" efficiency --unit pr --json --no-ingest --repo foo/bar --project other
[[ "$out" == "rc=2"* ]]; tap_check $? "efficiency --repo R --project P distintos sin --refresh: error de uso, no vacío" "got '$out'"
tap_run out 0 python3 "$TMP/err.py" compare --before 2026-11-01..2026-11-14 --after 2026-11-15..2026-11-28 --json --no-ingest --repo foo/bar --project other
[[ "$out" == "rc=2"* ]]; tap_check $? "compare --repo R --project P distintos sin --refresh: error de uso" "got '$out'"
tap_run out 0 python3 "$TMP/err.py" efficiency --unit pr --json --no-ingest --repo=-x/y
[[ "$out" == "rc=2"* ]]; tap_check $? "--repo que empieza con - es un error de uso, no llega a gh" "got '$out'"
scen s15
tap_run out 0 python3 "$TMP/stale.py"
tap_run out 0 python3 "$TMP/err.py" efficiency --unit pr --no-ingest
[[ "$out" == *"antes de la migración 7"* ]]; tap_check $? "efficiency avisa de los PRs guardados sin sus reviews (antes de la migración 7)" "got '$out'"
tap_run out 0 python3 "$TMP/err.py" compare --from-export "$TMP/old-export.json" --before 2026-11-01..2026-11-14 --after 2026-11-15..2026-11-28 --json
[[ "$out" == "rc=0"* ]]; tap_check $? "compare --from-export lee un export de antes de la migración 7 (sin las columnas nuevas de los PRs)" "got '$out'"

tap_done
