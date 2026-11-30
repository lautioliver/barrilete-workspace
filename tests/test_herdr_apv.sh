#!/usr/bin/env bash
# El árbol de agentes en vivo (alt+v): `bk _apv` (lib/herdr_apv.py) y la geometría de herdr/mods/hub/apv.js.
# El supervisor y el hook leen de carpetas temporales (XDG_STATE_HOME, BK_STATE_DIR): no toca el estado real
# ni abre Herdr. La geometría corre en node, sin Herdr.
set -u
HERE="$(cd "$(dirname "$0")" && pwd)"; ROOT="$(dirname "$HERE")"
. "$ROOT/scripts/agents/tap.sh"
tap_begin "tests/test_herdr_apv.sh"
TMP=$(mktemp -d); tap_at_exit 'rm -rf "$TMP"'

export XDG_STATE_HOME="$TMP/state" BK_STATE_DIR="$TMP/hook" PYTHONPYCACHEPREFIX="$TMP/pycache" BK_CACHE_DIR="$TMP/cache"
mkdir -p "$BK_STATE_DIR"
STORE="$XDG_STATE_HOME/bk/supervisor"
# Un hc falso: «read» imprime $TMP/screen y cualquier otra cosa se anota en $TMP/hc.log (no hay terminal real)
cat >"$TMP/hc" <<'SH'
#!/bin/sh
if [ "$1" = read ]; then cat "$(dirname "$0")/screen" 2>/dev/null; else echo "$*" >>"$(dirname "$0")/hc.log"; fi
SH
chmod +x "$TMP/hc"; : >"$TMP/screen"
export BK_HC="$TMP/hc"
# Un gh falso: anota cada llamada en $TMP/gh.log e imprime $TMP/prs.json (sin él, falla como sin red)
mkdir -p "$TMP/fake"
cat >"$TMP/fake/gh" <<'SH'
#!/bin/sh
d="$(dirname "$0")/.."; echo "$*" >>"$d/gh.log"
[ -f "$d/prs.json" ] && cat "$d/prs.json" || { echo "sin red" >&2; exit 1; }
SH
chmod +x "$TMP/fake/gh"
apv() { PATH="$TMP/fake:$PATH" python3 "$ROOT/lib/herdr_apv.py" "$@"; }
q() {   # $1: expresión sobre d (el JSON) y N (nodos por id); sin JSON o con un error imprime ERROR (el caso falla, no corta)
  python3 -c 'import json,sys
try:
    d=json.load(sys.stdin); print(eval(sys.argv[1], {"d": d, "N": {n["id"]: n for n in d.get("nodes", [])}}))
except Exception as e:
    print("ERROR", type(e).__name__, e)' "$1"
}

# --demo: la escena de ejemplo, con una sola caja que te pregunta
out=$(apv --demo)
[ "$(printf '%s' "$out" | q '",".join(n["id"] for n in d["nodes"])')" = "you,sup,opus,agy,i39,i41,rev,i38" ]
tap_check $? "apv --demo: los ids de la escena de ejemplo"
[ "$(printf '%s' "$out" | q '(d["demo"], [n["id"] for n in d["nodes"] if n["state"] == "ask"])')" = "(True, ['i41'])" ]
tap_check $? "apv --demo: marca demo y una sola caja ask (#41)"

# La pantalla de una pregunta de Claude Code (copiada del formato real): pestañas, la pregunta, opciones con
# descripción y las dos que piden escribir. Arriba, una lista numerada de la charla que no es del menú.
cat >"$TMP/screen" <<'TXT'
● Hice esto:
  1. una lista de la charla
  2. que no es una opción
────────────────────────────────────────
←  ☐ Permisos  ☐ Sin latido  ✔ Submit  →

│ ¿La bandeja deja aprobar permisos
│ con una tecla?

❯ 1. Solo mostrar (Recomendado)
     Para aprobarlo vas a su terminal.
  2. Sí, 1-3 también
     1 sí, 3 no.
  3. Type something.
────────────────────────────────────────
  4. Chat about this

Enter to select · Tab/Arrow keys to navigate · Esc to cancel
TXT
pq() { python3 -c 'import sys,json; sys.path.insert(0, sys.argv[1]); import herdr_apv as H
print(eval(sys.argv[2], {"H": H, "T": open(sys.argv[3]).read()}))' "$ROOT/lib" "$1" "$TMP/screen"; }
[ "$(pq 'H.parse_question(T)["tabs"], H.parse_question(T)["question"]')" = "(['Permisos', 'Sin latido', 'Submit'], '¿La bandeja deja aprobar permisos con una tecla?')" ]
tap_check $? "parse_question: las pestañas y la pregunta de varias líneas" "$(pq 'H.parse_question(T)')"
[ "$(pq '[(o["n"], o["label"], o["desc"], o["free"]) for o in H.parse_question(T)["options"]]')" = "[(1, 'Solo mostrar (Recomendado)', 'Para aprobarlo vas a su terminal.', False), (2, 'Sí, 1-3 también', '1 sí, 3 no.', False), (3, 'Type something.', '', True), (4, 'Chat about this', '', True)]" ]
tap_check $? "parse_question: las opciones con su descripción; las que piden escribir, marcadas" "$(pq 'H.parse_question(T)')"
[ "$(pq '[o["label"] for o in H.parse_question("charla\n  1. de la charla\ntexto\nReady to submit?\n\n❯ 1. Submit answers\n  2. Cancel\n\nEnter to select · Esc to cancel")["options"]]')" = "['Submit answers', 'Cancel']" ]
tap_check $? "parse_question: sin bloque de pregunta, no levanta listas de la charla"
# Una pregunta corta va suelta, sin el marco │ (copiada de Claude Code 2.1.332)
SHORT='──────────\n←  ☐ Color  ☐ Fruta  ✔ Submit  →\n\n¿Qué color?\n\n❯ 1. Rojo\n     Color rojo\n  2. Verde\n     Color verde\n  3. Type something.\n──────────\n  4. Chat about this\n\nEnter to select · Tab/Arrow keys to navigate · Esc to cancel'
[ "$(pq 'H.parse_question("'"$SHORT"'")["question"], [o["label"] for o in H.parse_question("'"$SHORT"'")["options"]][:2]')" = "('¿Qué color?', ['Rojo', 'Verde'])" ]
tap_check $? "parse_question: la pregunta corta, sin marco │" "$(pq 'H.parse_question("'"$SHORT"'")')"
# La última pestaña de una pregunta de varias: la revisión, sin «Enter to select»; 1 la envía
REVIEW='──────────\n←  ☒ Color  ☒ Fruta  ✔ Submit  →\n\nReview your answers\n\n ● ¿Qué color?\n   → Verde\n ● ¿Qué fruta?\n   → Pera\n\n❯ 1. Submit answers\n  2. Cancel\n\n\n'
[ "$(pq 'H.parse_question("'"$REVIEW"'")')" = "{'tabs': ['Color', 'Fruta', 'Submit'], 'question': 'Revisá tus respuestas: ¿Qué color? → Verde · ¿Qué fruta? → Pera', 'options': [{'n': 1, 'label': 'Submit answers', 'desc': '', 'free': False}, {'n': 2, 'label': 'Cancel', 'desc': '', 'free': False}], 'multi': False}" ]
tap_check $? "parse_question: la revisión de varias pestañas, con lo elegido y Submit/Cancel" "$(pq 'H.parse_question("'"$REVIEW"'")')"
[ "$(pq 'H.parse_question("Review your answers\n\n ● ¿Qué color?\n   → Verde\n\n  1. una lista de la charla\n  2. que no es el menú\n> ")')" = None ]
tap_check $? "parse_question: «Review your answers» seguido de una lista sin Submit no es una pregunta"
[ "$(pq 'H.parse_question("● listo\n  1. hecho\n> "), H.parse_question("")')" = "(None, None)" ]
tap_check $? "parse_question: sin «Enter to select» no hay pregunta"
[ "$(pq 'H.parse_permission("x\n────────────\n Bash command\n   rm -rf build\n Do you want to proceed?\n ❯ 1. Yes\n")')" = "{'text': 'Bash command\nrm -rf build', 'prompt': 'Do you want to proceed?'}" ]
tap_check $? "parse_permission: lo que pide, entre la raya y «Do you want…»"

# --key: relee la pantalla y aprieta la tecla solo si es una opción que se elige
: >"$TMP/hc.log"
[ "$(apv --key t7 2 | q '(d["ok"], d["chose"])')" = "(True, 'Sí, 1-3 también')" ] && [ "$(cat "$TMP/hc.log")" = "keys t7 2" ]
tap_check $? "apv --key: aprieta la opción en esa terminal" "$(cat "$TMP/hc.log")"
: >"$TMP/hc.log"
r3=$(apv --key t7 3 | q 'd["ok"]'); r9=$(apv --key t7 9 | q 'd["ok"]'); rx=$(apv --key t7 01 | q 'd["ok"]')
rs=$(apv --key t7 " 1" | q 'd["ok"]')
[ "$r3 $r9 $rx $rs" = "False False False False" ] && [ ! -s "$TMP/hc.log" ]
tap_check $? "apv --key: no manda nada si la opción pide escribir, no existe o no es un número" "$r3 $r9 $rx $rs $(cat "$TMP/hc.log")"
cp "$TMP/screen" "$TMP/screen.q"; printf '● listo\n> \n' >"$TMP/screen"
[ "$(apv --key t7 1 | q 'd["ok"]')" = False ] && [ ! -s "$TMP/hc.log" ]
tap_check $? "apv --key: si la pantalla ya no muestra la pregunta, no manda nada"
cp "$TMP/screen.q" "$TMP/screen"

# --reconcile: sin estado, nada que cambiar
[ "$(apv --reconcile | q '(d["ok"], d["text"])')" = "(True, 'reconcile: nada que cambiar')" ]
tap_check $? "apv --reconcile: corre el reconcile del supervisor y lo dice en una línea"

# Sin supervisor: vos y el supervisor, 0/3 slots
code=0; out=$(trap - ERR; apv) || code=$?
[ "$code" = 0 ] && [ "$(printf '%s' "$out" | q '([n["id"] for n in d["nodes"]], d["slots"], d["error"], N["you"]["line"])')" = "(['you', 'sup'], [0, 3], None, 'nada te espera')" ]
tap_check $? "apv sin supervisor: dos nodos, 0/3 slots y nada te espera" "$out"

# Un estado de prueba: dos planes reservados y uno pendiente; la sesión de #38 te pregunta según el hook
mkdir -p "$STORE"
# Los worktrees de #38, #39 y #42 existen y son de o/r en GitHub: su PR y su CI salen del gh falso
export WT="$TMP/wt"
for n in 38 39 42 70 99; do git init -q "$WT/$n" && git -C "$WT/$n" remote add origin https://github.com/o/r.git; done
python3 - "$STORE" "$BK_STATE_DIR" <<'PY'
import json, os, sys, time, uuid
from datetime import datetime, timezone, timedelta
store, hook = sys.argv[1:]
now = datetime.now(timezone.utc)
iso = lambda m: (now - timedelta(minutes=m)).isoformat(timespec="seconds").replace("+00:00", "Z")
u = lambda: str(uuid.uuid4())
def asg(num, role="implementer", kind="issue", provider="claude", model="anthropic/sonnet"):
    return {"task_id": u(), "lease_id": u(), "resource_kind": kind, "resource_number": num, "task_type": "feature",
            "area": "herdr", "priority": "normal", "critical": False, "risk_flags": [], "provider": provider,
            "model_id": model, "harness": "claude-code", "role": role, "worktree": f"{os.environ['WT']}/{num}"}
def lease(status, sid=None, started=None, beat=None, stale=None, ended=None):
    run = started is not None
    return {"status": status, "pid": 4242 if run else None, "process_start": "x" if run else None,
            "session_id": sid if run else None, "started_at": iso(started) if run else None,
            "last_heartbeat_at": iso(beat) if run else None, "stale_at": iso(stale) if stale is not None else None,
            "ended_at": iso(ended) if ended is not None else None}
a = [asg(38, model="anthropic/haiku"), asg(39), asg(40), asg(66, "reviewer", "pr", "codex", "openai/gpt-5.5")]
c = [asg(42), asg(70, "reviewer", "pr"), asg(99, "reviewer", "pr")]
p = [asg(41)]
ra, rc, rp = u(), u(), u()
plans = [
    {"plan": {"schema": "bk.supervisor-plan.v1", "run_id": ra, "assignments": a}, "status": "reserved",
     "created_at": iso(20), "approved_at": iso(19), "closed_at": None, "queue_reason": None,
     "leases": {a[0]["lease_id"]: lease("running", "sid-ask", 15, 1),
                a[1]["lease_id"]: lease("stale", "sid-stale", 15, 8, stale=3),
                a[2]["lease_id"]: lease("completed", "sid-old", 300, 200, ended=120),
                a[3]["lease_id"]: lease("cancelled", ended=10)}},
    {"plan": {"schema": "bk.supervisor-plan.v1", "run_id": rc, "assignments": c}, "status": "reserved",
     "created_at": iso(30), "approved_at": iso(29), "closed_at": None, "queue_reason": None,
     "leases": {c[0]["lease_id"]: lease("completed", "sid-done", 25, 6, ended=5),
                c[1]["lease_id"]: lease("running", "sid-rev70", 4, 1), c[2]["lease_id"]: lease("running", "sid-rev99", 4, 1)}},
    {"plan": {"schema": "bk.supervisor-plan.v1", "run_id": rp, "assignments": p}, "status": "pending",
     "created_at": iso(2), "approved_at": None, "closed_at": None, "queue_reason": None},
]
json.dump({"schema": "bk.supervisor.v1", "plans": plans}, open(os.path.join(store, "state.json"), "w"))
ev = {"v": 1, "event_id": u(), "ts": iso(19), "kind": "plan.reserved", "run_id": ra, "assignment_count": 4,
      "implementer_count": 3, "priority": "normal", "reason_code": "human_approved"}
open(os.path.join(store, "events.jsonl"), "w").write(json.dumps(ev) + "\n")
json.dump({"pane": "t7", "state": "waiting", "wait": "question", "tool": "AskUserQuestion", "ts": time.time() - 60},
          open(os.path.join(hook, "sid-ask.json"), "w"))
json.dump({"ids": {"a": [x["lease_id"] for x in a], "c": c[0]["lease_id"], "rv": [c[1]["lease_id"], c[2]["lease_id"]], "rc": rc, "ra": ra, "rp": rp}},
          open(os.path.join(store, "ids.json"), "w"))
PY
IDS=$(cat "$STORE/ids.json")
id() { printf '%s' "$IDS" | q "$1"; }
L38="lease-$(id 'd["ids"]["a"][0]')"; L39="lease-$(id 'd["ids"]["a"][1]')"; L40="lease-$(id 'd["ids"]["a"][2]')"
L66="lease-$(id 'd["ids"]["a"][3]')"; L42="lease-$(id 'd["ids"]["c"]')"; PA="plan-$(id 'd["ids"]["ra"]')"; PP="plan-$(id 'd["ids"]["rp"]')"
R70="lease-$(id 'd["ids"]["rv"][0]')"; R99="lease-$(id 'd["ids"]["rv"][1]')"; PC="plan-$(id 'd["ids"]["rc"]')"

code=0; out=$(trap - ERR; apv) || code=$?
[ "$code" = 0 ] && [ "$(printf '%s' "$out" | q 'd["error"]')" = None ]
tap_check $? "apv con estado: lee sin error" "$out"
[ "$(printf '%s' "$out" | q '(N["'"$L38"'"]["state"], N["'"$L38"'"]["line"], N["'"$L38"'"]["pane"], N["'"$L38"'"]["edge"]["tone"])')" = "('ask', '? te pregunta', 't7', 'ask')" ]
tap_check $? "apv: el lease running cuya sesión espera una pregunta es ask, con su terminal" "$out"
[ "$(printf '%s' "$out" | q '(N["'"$L39"'"]["state"], N["'"$L39"'"]["line"].startswith("sin latido"), N["'"$L39"'"]["edge"]["tone"])')" = "('stale', True, 'warn')" ]
tap_check $? "apv: el lease stale se ve sin latido"
[ "$(printf '%s' "$out" | q '("'"$L66"'" in N, "'"$L40"'" in N)')" = "(False, False)" ]
tap_check $? "apv: ni el lease cancelled ni el completed viejo aparecen"
[ "$(printf '%s' "$out" | q '(N["'"$L42"'"]["state"], N["'"$L42"'"]["col"], N["'"$L38"'"]["parent"])')" = "('done', 3, '$PA')" ]
tap_check $? "apv: un completed de hace 5 min se ve hecho; los implementadores cuelgan de su plan"
[ "$(printf '%s' "$out" | q '(N["'"$PP"'"]["state"], N["'"$PP"'"]["line"], N["'"$PA"'"]["edge"]["text"].endswith("reservó issue y slots"))')" = "('ask', 'espera tu bk approve', True)" ]
tap_check $? "apv: el plan pendiente espera tu approve; la línea del plan dice su último evento"
[ "$(printf '%s' "$out" | q '(d["slots"], N["sup"]["line"], N["you"]["line"])')" = "([2, 3], '2/3 slots', '2 te esperan')" ]
tap_check $? "apv: el stale retiene su slot (2/3) y vos tenés dos cosas esperando" "$(printf '%s' "$out" | q '(d["slots"], N["sup"]["line"], N["you"]["line"])')"

[ "$(printf '%s' "$out" | q '(N["'"$L38"'"]["models"], N["'"$L39"'"]["models"][0]["text"])')" = "([{'provider': 'claude', 'text': 'claude · haiku'}], 'claude · sonnet')" ]
tap_check $? "apv: cada tarea lleva la etiqueta proveedor · modelo" "$(printf '%s' "$out" | q 'N["'"$L38"'"].get("models")')"
[ "$(printf '%s' "$out" | q 'N["'"$PA"'"]["models"]')" = "[{'provider': 'claude', 'text': 'haiku · sonnet'}, {'provider': 'codex', 'text': 'gpt-5.5'}]" ]
tap_check $? "apv: el plan lleva los modelos de sus tareas, uno por proveedor y sin repetir" "$(printf '%s' "$out" | q 'N["'"$PA"'"].get("models")')"

[ "$(printf '%s' "$out" | q '(N["'"$L38"'"]["ask"]["kind"], N["'"$L38"'"]["ask"]["question"], len(N["'"$L38"'"]["ask"]["options"]))')" = "('question', '¿La bandeja deja aprobar permisos con una tecla?', 4)" ]
tap_check $? "apv: la caja que te pregunta trae la pregunta leída de su pantalla" "$(printf '%s' "$out" | q 'N["'"$L38"'"].get("ask")')"
[ "$(printf '%s' "$out" | q 'd["waiting"] == ["'"$L38"'", "'"$PP"'", "'"$L39"'"]')" = True ]
tap_check $? "apv: te espera primero la pregunta, después el plan por aprobar y después el sin latido" "$(printf '%s' "$out" | q 'd["waiting"]')"

# El PR de cada tarea y su CI: #38 por la rama claude/38-…, #42 por el «Closes» que ve GitHub; #39 no abrió PR
cat >"$TMP/prs.json" <<'JSON'
[{"number": 70, "headRefName": "claude/38-algo", "closingIssuesReferences": [],
  "statusCheckRollup": [{"conclusion": "SUCCESS"}, {"conclusion": "FAILURE"}, {"state": "PENDING"}]},
 {"number": 71, "headRefName": "otra", "closingIssuesReferences": [{"number": 42, "repository": {"name": "r", "owner": {"login": "o"}}}],
  "statusCheckRollup": [{"conclusion": "SUCCESS"}]}]
JSON
: >"$TMP/gh.log"
out=$(trap - ERR; apv | q '(N["'"$L38"'"].get("pr"), N["'"$L42"'"].get("pr"), N["'"$L39"'"].get("pr"))') || true
[ "$out" = "({'n': 70, 'ci': 'fail'}, {'n': 71, 'ci': 'ok'}, None)" ]
tap_check $? "apv: cada tarea lleva su PR con el CI; la que no abrió PR, nada" "$out"
PATH="$TMP/fake:$PATH" tap_run snap 0 python3 "$ROOT/lib/herdr_apv.py"
[ "$(printf '%s' "$snap" | q '(N["'"$R70"'"]["parent"], N["'"$R70"'"]["col"])')" = "('$L38', 4)" ]
tap_check $? "apv: el revisor cuelga de la tarea cuyo PR revisa, aunque sea de otro plan" "$snap"
[ "$(printf '%s' "$snap" | q 'N["'"$R99"'"]["parent"]')" = "$PC" ]
tap_check $? "apv: el revisor de un PR que no abrió ninguna tarea del árbol sigue colgando de su plan" "$snap"
tap_run out 0 python3 -c 'import sys; sys.path.insert(0, sys.argv[1]); import herdr_apv as H
H.A.repo_of = {"wa": "o/a", "wb": "o/b"}.get
i, rb, ra = {"id": "impl", "parent": "plan", "pr": {"n": 70, "ci": "ok"}}, {"id": "rb", "parent": "plan"}, {"id": "ra", "parent": "plan"}
H.hang_reviewers([(i, {"role": "implementer", "resource_kind": "issue", "resource_number": 38, "worktree": "wa"}),
                  (rb, {"role": "reviewer", "resource_kind": "pr", "resource_number": 70, "worktree": "wb"}),
                  (ra, {"role": "reviewer", "resource_kind": "pr", "resource_number": 70, "worktree": "wa"})])
print(rb["parent"], ra["parent"])' "$ROOT/lib"
[ "$out" = "plan impl" ]
tap_check $? "hang_reviewers: con el mismo número de PR en dos repos, el revisor cuelga solo de la tarea de su repo" "$out"
apv >/dev/null 2>&1 || true
[ "$(grep -c . "$TMP/gh.log")" = 1 ] && grep -q '^pr list --state open .*-R o/r$' "$TMP/gh.log"
tap_check $? "apv: un solo gh pr list por repo, guardado entre lecturas" "$(cat "$TMP/gh.log")"
rm "$TMP/prs.json"; : >"$TMP/gh.log"
out=$(trap - ERR; BK_CACHE_DIR="$TMP/cache-vacia" apv | q '(d["error"], N["'"$L38"'"].get("pr"))') || true
[ "$out" = "(None, None)" ] && [ -s "$TMP/gh.log" ]
tap_check $? "apv: sin red y sin nada guardado, las cajas quedan sin PR y sin error" "$out"
out=$(trap - ERR; python3 -c 'import sys; sys.path.insert(0, sys.argv[1]); import herdr_apv as H, herdr_hub as HUB
HUB.cached = lambda k, f, fresh=False: ([{"number": 66, "headRefName": "x", "statusCheckRollup": [{"state": "PENDING"}]}], False)
H.A.repo_of = lambda d: "o/r"
n = {}; H.pr_status([n], [{"resource_kind": "pr", "resource_number": 66, "worktree": sys.argv[2]}]); print(n.get("pr"))' "$ROOT/lib" "$TMP") || true
[ "$out" = "{'n': 66, 'ci': 'pending'}" ]
tap_check $? "pr_status: el revisor lleva el PR que revisa" "$out"

# Si el hook dice que trabaja, ya no te pregunta
python3 -c 'import json,sys; p=sys.argv[1]; d=json.load(open(p)); d["state"]="working"; json.dump(d, open(p,"w"))' "$BK_STATE_DIR/sid-ask.json"
python3 -c 'import json,sys; p=sys.argv[1]; d=json.load(open(p)); d["tool"]="Edit"; json.dump(d, open(p,"w"))' "$BK_STATE_DIR/sid-ask.json"
out=$(trap - ERR; apv | q '(N["'"$L38"'"]["state"], N["'"$L38"'"]["line"], N["'"$L38"'"]["ask"])') || true
[ "$out" = "('working', 'editando · hace 1 min', None)" ]
tap_check $? "apv: con el hook en working, el lease trabaja y dice qué está haciendo" "$out"

# Un state.json roto no tira el panel: lo dice y sale con 0
printf '{roto' >"$STORE/state.json"
code=0; out=$(trap - ERR; apv) || code=$?
[ "$code" = 0 ] && [ "$(printf '%s' "$out" | q '(bool(d["error"]), [n["id"] for n in d["nodes"]])')" = "(True, ['you', 'sup'])" ]
tap_check $? "apv con state.json roto: error en el JSON y exit 0" "$code $out"

# bin/bk despacha _apv y rechaza otros argumentos
out=$(trap - ERR; BK_BACKEND=tmux "$ROOT/bin/bk" _apv --demo 2>&1 | q 'd["demo"]') || true
[ "$out" = True ]
tap_check $? "bk _apv --demo llega a herdr_apv.py" "$out"
code=0; (trap - ERR; apv --otra >/dev/null 2>&1) || code=$?; [ "$code" = 2 ]
tap_check $? "apv: un argumento desconocido sale con 2"

# La geometría del mod: hojas en filas, padres a la altura media, y los tramos de cada familia
out=$(trap - ERR; node --input-type=module - "$ROOT/herdr/mods/hub/apv.js" 2>&1 <<'JS'
import fs from 'node:fs';
import assert from 'node:assert/strict';
const src = fs.readFileSync(process.argv[2], 'utf8').replace(/^import [\s\S]*?;$/gm, '')
  .replace(/export default class Apv extends View/, 'class Apv').replace(/export function/g, 'function');
const { layout, edges, fit, providerColor, since, pickable, ciLabel } = new Function('View', src + '\nreturn { layout, edges, fit, providerColor, since, pickable, ciLabel };')(class {});
const nodes = [
  { id: 'you', parent: null, col: 0 }, { id: 'sup', parent: 'you', col: 1 },
  { id: 'p', parent: 'sup', col: 2 }, { id: 'a', parent: 'p', col: 3, edge: { text: 'te pregunta', tone: 'ask' } },
  { id: 'b', parent: 'p', col: 3 }, { id: 'r', parent: 'a', col: 4 },
];
const g = layout(nodes), P = g.pos;
assert.ok(P.a.y === P.b.y && P.b.x > P.a.x, 'las hojas del mismo nivel van en columnas seguidas');
assert.equal(P.p.x, (P.a.x + P.b.x) / 2, 'el padre, centrado sobre sus hijos');
assert.equal(P.sup.x, P.p.x);
assert.ok(P.sup.y > P.you.y && P.p.y > P.sup.y && P.r.y > P.a.y, 'cada nivel más abajo');
assert.ok(g.width >= P.b.x + P.b.w && g.height >= P.r.y + 46, 'el lienzo contiene todo');
const es = edges(nodes, P, g.kids);
const toA = es.find((e) => e.child === 'a');
assert.equal(toA.kind, 'v'); assert.equal(toA.tone, 'ask');
assert.equal(toA.y + toA.len, P.a.y, 'el tramo baja hasta la caja del hijo');
assert.equal(toA.x, P.a.x + P.a.w / 2, 'por el centro del hijo');
assert.equal(es.filter((e) => e.kind === 'h').length, 1, 'una sola barra horizontal: la de la familia con dos hijos');
assert.equal(es.filter((e) => e.child).length, 5, 'un tramo por hijo');
const lone = layout([{ id: 'x', parent: 'nadie', col: 3 }]);
assert.ok(lone.pos.x, 'un nodo sin padre igual se ubica');
const roomy = fit(2, 1000, 800);
assert.equal(roomy.w, 250, 'con pocas hojas, cajas anchas hasta el tope');
assert.ok(roomy.level > 82 && roomy.level <= 120, 'con alto de sobra, niveles más altos, con tope');
assert.deepEqual(fit(8, 600, 300), { w: 160, level: 82 }, 'con poco lugar, los mínimos');
const wide = layout(nodes, 200, 100, 1200);
assert.ok(wide.pos.a.x > 14 && wide.pos.b.x + 200 < 1200 - 14, 'si sobra ancho, el árbol queda centrado');
assert.equal(wide.pos.b.x - wide.pos.a.x, 216, 'las columnas usan el ancho calculado');
assert.equal(since(1000, 1000 + 9 * 60), '9 min'); assert.equal(since(1000, 1030), 'recién'); assert.equal(since(0), '');
const q = { kind: 'question', multi: false, options: [{ n: 1, free: false }, { n: 2, free: true }, { n: 3, free: false }] };
assert.deepEqual(pickable(q).map((o) => o.n), [1, 3], 'con una tecla, solo las opciones que no piden escribir');
assert.deepEqual(pickable({ ...q, multi: true }), [], 'una pregunta de varias respuestas va a la terminal');
assert.deepEqual(pickable({ kind: 'permission' }), [], 'un permiso no se aprueba con una tecla');
const th = { ansi11: 'naranja', ansi2: 'verde', ansi4: 'azul', dim: 'gris' };
assert.deepEqual(['claude', 'codex', 'agy', 'unknown'].map((p) => providerColor(th, p)), ['naranja', 'verde', 'azul', 'gris'],
  'la etiqueta del modelo toma el color de su proveedor; uno desconocido, gris');
assert.deepEqual([
  ciLabel({ title: '#38', pr: { n: 70, ci: 'fail' } }), ciLabel({ title: 'PR #66', pr: { n: 66, ci: 'pending' } }),
  ciLabel({ title: '#42', pr: { n: 71, ci: 'none' } }), ciLabel({ title: 'PR #66', pr: { n: 66, ci: 'none' } }),
  ciLabel({ title: '#39' })],
  [['PR #70 ✗', 'fail'], ['CI ●', 'pending'], ['PR #71', 'none'], ['', 'none'], null],
  'el chip del CI: PR y marca; un revisor, solo el CI; sin checks, solo el PR; sin PR, nada');
process.stdout.write('ok');
JS
) || true
[ "$out" = ok ]
tap_check $? "apv.js: el árbol ubica hojas, padres, barras y tramos; colores, «hace» y las opciones que se eligen con tecla" "$out"

tap_done
