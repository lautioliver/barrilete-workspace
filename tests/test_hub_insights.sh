#!/usr/bin/env bash
# shellcheck disable=SC2154,SC2319,SC2016  # tap_run asigna por nombre las variables que se leen después (out); tap_check recibe $? de la aserción inmediata
# bk _hub insights (#111, ADR-004 decisión 6): el JSON de la pestaña Insights del hub de alt+u. Sale de bk insights --json
# (summary, trend, breakdown, efficiency, doctor): nunca lee transcripts ni calcula costos por su cuenta, así que los
# números tienen que ser los mismos que los de bk insights con los mismos filtros. Todo va a un HOME temporal, con un Herdr
# falso (tests/herdr_fake.py) y un gh falso: nada toca ~/.config/herdr-app, GitHub ni el store real.
set -u
HERE="$(cd "$(dirname "$0")" && pwd)"; ROOT="$(dirname "$HERE")"
TMP=$(cd "$(mktemp -d)" && pwd -P)
cleanup() { rm -rf "$TMP"; }
# shellcheck disable=SC1091  # tap.sh se carga en tiempo de ejecución
. "$ROOT/scripts/agents/tap.sh"
tap_begin "tests/test_hub_insights.sh"
tap_at_exit cleanup

unset TMUX TMUX_PANE HC_TERMINAL_ID ORCA_TERMINAL_HANDLE BK_BACKEND BK_ACCOUNT BK_ACCOUNT_CLAUDE BK_TASK_DIR BK_PROJECT CODEX_HOME BK_CACHE_DIR \
      XDG_CACHE_HOME BK_HUB_DEBUG BK_HERDR_APP
export PYTHONPYCACHEPREFIX="$TMP/pycache" TZ=America/Argentina/Buenos_Aires ROOT HD_FAKE="$TMP/hd" \
       BK_FORCE=1 BK_BOT=0 BK_HERDR_WAIT=1 BK_HERDR_OPEN=true GIT_SSH_COMMAND=false GIT_TERMINAL_PROMPT=0 BK_NO_SWEEP=1
mkdir -p "$TMP/fake" "$HD_FAKE"
for b in app hc; do
  n=$([ $b = app ] && echo herdr-app || echo hc)
  printf '#!/bin/sh\nexec python3 "%s/herdr_fake.py" %s "$@"\n' "$HERE" "$b" >"$TMP/fake/$n"
done
printf '#!/bin/sh\necho "$*" >>"$GH_LOG"\nexit 1\n' >"$TMP/fake/gh"
chmod +x "$TMP/fake"/*
export PATH="$TMP/fake:$PATH" GH_LOG="$TMP/gh.log"
: >"$GH_LOG"

scen() { export HOME="$TMP/$1/home" XDG_STATE_HOME="$TMP/$1/state" BK_VAULT="$TMP/$1/vault"; mkdir -p "$HOME" "$XDG_STATE_HOME" "$BK_VAULT/agents/data"; }
hub() { BK_BACKEND=herdr "$ROOT/bin/bk" _hub "$@"; }
ins() { python3 "$ROOT/lib/insights.py" "$@"; }
# jq -S -c: las mismas claves en el mismo orden, así se comparan los JSON sin mirar cómo los imprimió cada uno
norm() { jq -S -c "$1"; }

# gen.py <few|big>: el store con sus PRs en pr_outcomes y el repo con su remoto de GitHub.
#   few: opus a 4 USD por millón de entrada (250.000 tokens = 1,00 USD)
#     sA implementer issue 1 (1.000.000, 11-20)  sB review pr 10 (500.000, 11-21)   => PR 10: 1.500.000 tokens, 6,00, 2 rondas
#     sC implementer issue 2 (250.000, 11-23)    sE review pr 12 (500.000, 11-24)   => PR 12: 750.000 tokens, 3,00, 1 ronda
#     sU unattributed (100.000, 11-25)  sX Codex gpt-6.2-sol sin tarifa (200.000, 11-24, sin vínculo)  backfill (100.000, 11-10)
#   big: 100.000 eventos de 2.000 sesiones en 30 días, sin vínculos
cat >"$TMP/gen.py" <<'PY'
import json, os, subprocess, sys
sys.path.insert(0, os.path.join(os.environ["ROOT"], "lib"))
import insights_store as S
home, kind = os.environ["HOME"], sys.argv[1]
repo = os.path.join(home, "proj")
os.makedirs(repo, exist_ok=True)
subprocess.run(["git", "init", "-q", repo], check=True)
subprocess.run(["git", "-C", repo, "remote", "add", "origin", "git@github.com:acme/proj.git"], check=True)
c = S.connect()
COLS = "event_id, occurred_at, source, provider, model, harness, session_id, project, input_tokens, output_tokens, cache_read_tokens, cache_write_tokens, quality"
def ev(n, session, project, tokens, ts, model="claude-opus-5-5", harness="claude-code", quality="reported"):
    prov = "openai" if harness == "codex" else "anthropic"
    c.execute(f"INSERT INTO usage_events ({COLS}) VALUES (?,?,?,?,?,?,?,?,?,0,0,0,?)",
              (f"{harness}:e{n}", ts, "x", prov, model, harness, session, project, tokens, quality))
def link(session, project, role, issue, pr, level="inferred"):
    c.execute("INSERT INTO attribution_links (session_id, project, task_id, role, issue, pr, level, method, evidence, ts) VALUES (?,?,?,?,?,?,?,?,?,?)",
              (session, project, None, role, issue, pr, level, "command", "x", "2026-12-01T00:00:00Z"))
with c:
    if kind == "few":
        ev(1, "aaaaaaaa-A", "proj#1", 1000000, "2026-11-20T12:00:00.000Z"); link("aaaaaaaa-A", "proj#1", "implement", 1, None)
        ev(2, "bbbbbbbb-B", "proj#1", 500000, "2026-11-21T12:00:00.000Z"); link("bbbbbbbb-B", "proj#1", "review", None, 10)
        ev(3, "cccccccc-C", "proj#2", 250000, "2026-11-23T12:00:00.000Z"); link("cccccccc-C", "proj#2", "implement", 2, None)
        ev(4, "eeeeeeee-E", "proj#2", 500000, "2026-11-24T12:00:00.000Z"); link("eeeeeeee-E", "proj#2", "review", None, 12)
        ev(5, "uuuuuuuu-U", "proj", 100000, "2026-11-25T13:00:00.000Z"); link("uuuuuuuu-U", "proj", None, None, None, "unattributed")
        ev(6, "xxxxxxxx-X", "proj", 200000, "2026-11-24T12:00:00.000Z", model="gpt-6.2-sol", harness="codex")
        ev(7, None, "proj", 100000, "2026-11-10T12:00:00.000Z", quality="backfill")
        # los PRs ya están en pr_outcomes (#136): el hub no le pregunta a gh, los lee de ahí
        for n, issue, merged, rev in ((10, 1, "2026-11-22T00:00:00Z", 2), (12, 2, "2026-11-25T00:00:00Z", 1)):
            c.execute("INSERT INTO pr_outcomes (project, pr, issue, state, merged_at, fetched_at, title, created_at, reviews, blockers) "
                      "VALUES ('proj', ?, ?, 'merged', ?, '2026-12-01T00:00:00Z', ?, '2026-11-20T00:00:00Z', ?, ?)",
                      (n, issue, merged, f"PR {n}", rev, json.dumps([None] * rev)))
    else:
        rows = [(f"claude:b{i}", f"2026-11-{1 + i % 28:02d}T{i % 24:02d}:{i % 60:02d}:00.000Z", "x", "anthropic",
                 ("claude-opus-5-5", "claude-sonnet-5-5", "claude-haiku-5-5")[i % 3], "claude-code", f"s{i % 2000:05d}", f"proj{i % 7}",
                 1000 + i % 50, 10, 0, 0, "reported") for i in range(100000)]
        c.executemany(f"INSERT INTO usage_events ({COLS}) VALUES (?,?,?,?,?,?,?,?,?,?,?,?,?)", rows)
PY

# ---- los mismos números que bk insights, con los mismos filtros ----
scen a
tap_run out 0 python3 "$TMP/gen.py" few
OUT=$(hub insights)
got=$(jq -c 'type' <<<"$OUT")
[ "$got" = '"object"' ]; tap_check $? "hub insights: sale con 0 y un objeto JSON" "got '$got'"
want=$(ins summary --json --no-ingest | norm .); got=$(jq -S -c .summary <<<"$OUT")
[ "$got" = "$want" ]; tap_check $? "hub insights: summary es el de bk insights summary --json" "got '$got' want '$want'"
want=$(ins trend --group-by day --json --no-ingest | norm .rows); got=$(norm .days <<<"$OUT")
[ "$got" = "$want" ]; tap_check $? "hub insights: days es el de bk insights trend --group-by day --json" "got '$got'"
want=$(ins breakdown --by model --json --no-ingest | norm .rows); got=$(norm .models <<<"$OUT")
[ "$got" = "$want" ]; tap_check $? "hub insights: models es el de bk insights breakdown --by model --json" "got '$got'"
want=$(ins breakdown --by role --json --no-ingest | norm .rows); got=$(norm .roles <<<"$OUT")
[ "$got" = "$want" ]; tap_check $? "hub insights: roles es el de bk insights breakdown --by role --json, con el no atribuido" "got '$got'"
got=$(jq -c '(.roles // []) | map(.key) | index("(sin atribuir)") != null' <<<"$OUT")
[ "$got" = "true" ]; tap_check $? "hub insights: el no atribuido sale entre los roles" "got '$got'"
got=$(jq -c '.range' <<<"$OUT")
[ "$got" = '{"first":"2026-11-10","last":"2026-11-25"}' ]; tap_check $? "hub insights: el rango es del primer al último día con consumo" "got '$got'"

# con filtros: los mismos que le pasaría una persona a bk insights
F=(--since 2026-11-21 --until 2026-11-24 --project proj#2 --model claude-opus-5-5)
OUT=$(hub insights "${F[@]}")
want=$(ins summary --json --no-ingest "${F[@]}" | norm .); got=$(jq -S -c .summary <<<"$OUT")
[ "$got" = "$want" ]; tap_check $? "hub insights con filtros: summary igual a bk insights summary con los mismos filtros" "got '$got' want '$want'"
want=$(ins breakdown --by role --json --no-ingest "${F[@]}" | norm .rows); got=$(norm .roles <<<"$OUT")
[ "$got" = "$want" ]; tap_check $? "hub insights con filtros: roles igual a bk insights breakdown con los mismos filtros" "got '$got'"
got=$(jq -c '.summary.tokens.total' <<<"$OUT")
[ "$got" = "750000" ]; tap_check $? "hub insights con filtros: los filtros recortan de verdad (solo proj#2 de esos días)" "got '$got'"
OUT=$(hub insights --role review)
got=$(jq -c '[.summary.events, .summary.tokens.total]' <<<"$OUT")
[ "$got" = "[2,1000000]" ]; tap_check $? "hub insights --role: las sesiones de ese rol" "got '$got'"

# ---- las sesiones de mayor consumo ----
OUT=$(hub insights)
want=$(ins breakdown --by session --json --no-ingest | jq -S -c '.rows[0:10]'); got=$(norm .sessions <<<"$OUT")
[ "$got" = "$want" ]; tap_check $? "hub insights: sessions son las 10 primeras de bk insights breakdown --by session" "got '$got'"
got=$(jq -c '.sessions[0] | [.key, .project, .role, .tokens]' <<<"$OUT")
[ "$got" = '["aaaaaaaa-A","proj#1","implement",1000000]' ]; tap_check $? "hub insights: la sesión que más consumió va primera, con su proyecto y su rol" "got '$got'"
got=$(jq -c '(.sessions // []) | map(select(.key == "uuuuuuuu-U")) | .[0] | .role' <<<"$OUT")
[ "$got" = '"(sin atribuir)"' ]; tap_check $? "hub insights: una sesión sin vínculo sale como sin atribuir" "got '$got'"

# ---- KPIs por PR mergeado ----
got=$(ins efficiency --unit pr --json --no-ingest | jq -c '.accepted.n')
[ "$got" = "2" ]; tap_check $? "efficiency: dos PRs mergeados en el store de la prueba" "got '$got'"
got=$(jq -c '.prs.in_store' <<<"$OUT")
[ "$got" = "2" ]; tap_check $? "hub insights: prs.in_store cuenta los PRs de pr_outcomes" "got '$got'"
got=$(jq -c '.prs | [.merged, .tokens_avg, .cost_avg, .rounds_avg]' <<<"$OUT")
[ "$got" = "[2,1125000,4.5,1.5]" ]; tap_check $? "hub insights: por PR mergeado, tokens, costo y rondas promedio (los de bk insights efficiency)" "got '$got'"
want=$(ins efficiency --unit pr --json --no-ingest | jq -c '[.prs[] | select(.state == "MERGED") | .tokens] | add / length')
got=$(jq -c '.prs.tokens_avg' <<<"$OUT")
[ "$got" = "$want" ]; tap_check $? "hub insights: los tokens por PR salen de las filas de bk insights efficiency" "got '$got' want '$want'"

# ---- cobertura parcial y estados ----
got=$(jq -c '.summary.coverage | [.attributed_tokens, .unattributed_tokens]' <<<"$OUT")
[ "$got" = "[2250000,400000]" ]; tap_check $? "hub insights: cobertura parcial, tokens atribuidos y sin atribuir" "got '$got'"
got=$(jq -c '[.state, ((.unpriced // []) | map(.model))]' <<<"$OUT")
[ "$got" = '["ok",["gpt-6.2-sol"]]' ]; tap_check $? "hub insights: estado ok y los modelos sin tarifa (precio N/D)" "got '$got'"
got=$(jq -c '.unwired' <<<"$OUT")
[ "$got" = "[]" ]; tap_check $? "hub insights: sin proveedores en uso sin instrumentar, unwired vacío" "got '$got'"
mkdir -p "$HOME/.gemini/tmp/x/chats"; : >"$HOME/.gemini/tmp/x/chats/c1"
OUT=$(hub insights --fresh)
got=$(jq -c '.unwired' <<<"$OUT")
[ "$got" = '["gemini"]' ]; tap_check $? "hub insights: un proveedor en uso que no se ingiere sale en unwired" "got '$got'"

# ---- sin datos ----
scen b
OUT=$(hub insights)
got=$(jq -c '[.state, .summary.events, .days, .models, .sessions, .prs.merged, .range]' <<<"$OUT")
[ "$got" = '["empty",0,[],[],[],0,{"first":null,"last":null}]' ]; tap_check $? "hub insights sin datos: estado empty y todo vacío" "got '$got'"
got=$(jq -c '.summary.cost_usd' <<<"$OUT")
[ "$got" = "0.0" ] || [ "$got" = "0" ]; tap_check $? "hub insights sin datos: el costo es cero, no N/D" "got '$got'"
got=$(jq -c '.prs.in_store' <<<"$OUT")
[ "$got" = "0" ]; tap_check $? "hub insights sin PRs en el store: prs.in_store es 0" "got '$got'"

# ---- se guarda 60 s y --fresh vuelve a contar ----
scen c
tap_run out 0 python3 "$TMP/gen.py" few
OUT=$(hub insights)
cat >"$TMP/more.py" <<'PY'
import os, sys
sys.path.insert(0, os.path.join(os.environ["ROOT"], "lib"))
import insights_store as S
c = S.connect()
with c:
    c.execute("INSERT INTO usage_events (event_id, occurred_at, source, provider, model, harness, session_id, project, input_tokens, output_tokens, cache_read_tokens, cache_write_tokens, quality) VALUES ('claude:nuevo', '2026-11-26T12:00:00.000Z', 'x', 'anthropic', 'claude-opus-5-5', 'claude-code', 'nnnnnnnn-N', 'proj', 1000, 0, 0, 0, 'reported')")
PY
tap_run out 0 python3 "$TMP/more.py"
got=$(hub insights | jq -c .summary.events)
[ "$got" = "7" ]; tap_check $? "hub insights: se guarda un minuto" "got '$got'"
got=$(hub insights --fresh | jq -c .summary.events)
[ "$got" = "8" ]; tap_check $? "hub insights --fresh: vuelve a contar" "got '$got'"
got=$(hub insights --since 2026-11-26 | jq -c .summary.events)
[ "$got" = "1" ]; tap_check $? "hub insights: cada combinación de filtros tiene su propia copia guardada" "got '$got'"

# ---- --fresh ingiere los transcripts; sin --fresh el hub no ingiere ----
scen d
mkdir -p "$HOME/.claude/projects/p"
printf '%s\n' '{"type":"assistant","sessionId":"sess-1","timestamp":"2026-11-27T12:00:00.000Z","cwd":"/home/x/proj","message":{"id":"m1","model":"claude-opus-5-5","usage":{"input_tokens":1000,"output_tokens":10}}}' >"$HOME/.claude/projects/p/sess-1.jsonl"
got=$(hub insights | jq -c .summary.events)
[ "$got" = "0" ]; tap_check $? "hub insights no ingiere: el store sigue vacío" "got '$got'"
got=$(hub insights --fresh | jq -c .summary.events)
[ "$got" = "1" ]; tap_check $? "hub insights --fresh ingiere los transcripts antes de contar" "got '$got'"

# ---- 100.000 eventos ----
scen e
tap_run out 0 python3 "$TMP/gen.py" big
t0=$(date +%s)
OUT=$(hub insights)
secs=$(( $(date +%s) - t0 ))
got=$(jq -c '[.summary.events, (.days | length), (.sessions | length), (.models | length)]' <<<"$OUT")
[ "$got" = "[100000,29,10,3]" ]; tap_check $? "hub insights con 100.000 eventos: los totales, los días, diez sesiones y tres modelos" "got '$got'"
[ "$secs" -lt 20 ]; tap_check $? "hub insights con 100.000 eventos: responde en menos de 20 s" "tardó $secs s"
want=$(ins summary --json --no-ingest | norm .); got=$(jq -S -c .summary <<<"$OUT")
[ "$got" = "$want" ]; tap_check $? "hub insights con 100.000 eventos: el mismo summary que bk insights" "got '$got'"

# ---- breakdown --by session (lo que alimenta la tabla de sesiones) ----
scen f
tap_run out 0 python3 "$TMP/gen.py" few
got=$(ins breakdown --by session --json --no-ingest | jq -c '.rows | map([.key, .project, .role, .tokens])[0:3]')
[ "$got" = '[["aaaaaaaa-A","proj#1","implement",1000000],["bbbbbbbb-B","proj#1","review",500000],["eeeeeeee-E","proj#2","review",500000]]' ]; tap_check $? "breakdown --by session: sesión, proyecto, rol y tokens, de más a menos" "got '$got'"
got=$(ins breakdown --by session --json --no-ingest | jq -c '.rows | map(select(.key == "(sin sesión)")) | map(.tokens)')
[ "$got" = "[100000]" ]; tap_check $? "breakdown --by session: los eventos sin sesión (backfill) juntos en una fila" "got '$got'"

# ---- el hub no usa la red: efficiency sale de pr_outcomes, sin gh (el gh falso falla y anota cada llamada) ----
scen g
tap_run out 0 python3 "$TMP/gen.py" few
: >"$GH_LOG"
OUT=$(hub insights --fresh)
got=$(jq -c '[.state, .prs.merged, (.errors | length)]' <<<"$OUT")
[ "$got" = '["ok",2,0]' ]; tap_check $? "hub insights --fresh con gh que falla: los PRs salen de pr_outcomes y no hay errores" "got '$got'"
OUT=$(hub insights)
got=$(jq -c '.prs.merged' <<<"$OUT")
[ "$got" = "2" ]; tap_check $? "hub insights: los PRs mergeados de pr_outcomes" "got '$got'"
got=$(wc -l <"$GH_LOG" | tr -d ' ')
[ "$got" = "0" ]; tap_check $? "hub insights (con y sin --fresh) no llama a gh" "gh llamado $got veces"
tap_run out 0 python3 "$ROOT/lib/insights.py" efficiency --unit pr --json --no-ingest
got=$(wc -l <"$GH_LOG" | tr -d ' ')
[ "$got" = "0" ]; tap_check $? "efficiency sin --refresh no llama a gh" "gh llamado $got veces"
tap_run out 0 python3 "$ROOT/lib/insights.py" efficiency --unit pr --json --no-ingest --refresh
got=$(wc -l <"$GH_LOG" | tr -d ' ')
[ "$got" = "1" ]; tap_check $? "efficiency --refresh sí le pregunta a gh (una vez por repo)" "gh llamado $got veces"
r=0; [ ! -e "$HOME/.cache/bk/metrics.json" ] || r=1
tap_check $r "efficiency ya no escribe ~/.cache/bk/metrics.json"

# ---- bk _hub status: los tokens de hoy salen del store, sin caché de usage ----
scen h
cat >"$TMP/today.py" <<'PY'
import os, sys
from datetime import datetime
sys.path.insert(0, os.path.join(os.environ["ROOT"], "lib"))
import insights_store as S
c = S.connect()
ts = datetime.now().replace(hour=12, minute=0, second=0, microsecond=0).astimezone().astimezone(__import__("datetime").timezone.utc).strftime("%Y-%m-%dT%H:%M:%S.000Z")
with c:
    c.execute("INSERT INTO usage_events (event_id, occurred_at, source, provider, model, harness, session_id, project, input_tokens, output_tokens, cache_read_tokens, cache_write_tokens, quality) VALUES ('claude:hoy', ?, 'x', 'anthropic', 'claude-opus-5-5', 'claude-code', 's', 'proj', 1000000, 100000, 5000000, 0, 'reported')", (ts,))
PY
tap_run out 0 python3 "$TMP/today.py"
mkdir -p "$TMP/suelta"
OUT=$(hub status "$TMP/suelta")
want=$(python3 "$ROOT/lib/usage.py" --json | jq -c '[.tokens, .cost_usd]'); got=$(jq -c '[.tokens_today, .cost_today]' <<<"$OUT")
[ "$got" = "$want" ]; tap_check $? "status: tokens_today y cost_today salen del store, como bk tokens --json" "got '$got' want '$want'"
[ "$got" != "[null,null]" ]; tap_check $? "status: con consumo de hoy en el store, tokens_today no es null" "got '$got'"
sleep 1
r=0; [ ! -e "$HOME/.cache/barrilete" ] || r=1
tap_check $r "status: no escribe ninguna caché de usage en ~/.cache/barrilete"

# ---- hallazgos de la autorevisión ----
scen i
tap_run out 0 python3 "$TMP/gen.py" few
cat >"$TMP/pipe.py" <<'PY'
import os, sys
sys.path.insert(0, os.path.join(os.environ["ROOT"], "lib"))
import insights_store as S
c = S.connect()
with c:
    c.execute("INSERT INTO usage_events (event_id, occurred_at, source, provider, model, harness, session_id, project, input_tokens, output_tokens, cache_read_tokens, cache_write_tokens, quality) VALUES ('claude:pipe', '2026-11-26T12:00:00.000Z', 'x', 'anthropic', 'claude-opus-5-5', 'claude-code', 'pppppppp-P', 'a|b', 1000, 0, 0, 0, 'reported')")
PY
tap_run out 0 python3 "$TMP/pipe.py"
got=$(ins breakdown --by session --json --no-ingest | jq -c '.rows | map(select(.key == "pppppppp-P")) | map([.project, .role])')
[ "$got" = '[["a|b","(sin atribuir)"]]' ]; tap_check $? "breakdown --by session: un proyecto con | en el nombre no rompe la consulta" "got '$got'"
# ---- el hub de Herdr: nada sobre la instalación real ----
r=0; [ ! -e "$HOME/.config/herdr-app" ] || r=1
tap_check $r "hub insights no escribe en ~/.config/herdr-app"
tap_run out 0 python3 -c "import sys; sys.path.insert(0, '$ROOT/lib'); import herdr_hub; print(' '.join(herdr_hub.TOPICS))"
case " $out " in *" insights "*) r=0 ;; *) r=1 ;; esac
tap_check $r "hub: la lista de temas incluye insights" "got '$out'"
case " $out " in *" stats "*) r=1 ;; *) r=0 ;; esac
tap_check $r "hub: el tema stats ya no existe (lo reemplaza insights)" "got '$out'"

tap_done
