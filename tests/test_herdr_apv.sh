#!/usr/bin/env bash
# El árbol de agentes en vivo (alt+v): `bk _apv` (lib/herdr_apv.py) y la geometría de herdr/mods/hub/apv.js.
# El supervisor y el hook leen de carpetas temporales (XDG_STATE_HOME, BK_STATE_DIR): no toca el estado real
# ni abre Herdr. La geometría corre en node, sin Herdr.
set -u
HERE="$(cd "$(dirname "$0")" && pwd)"; ROOT="$(dirname "$HERE")"
. "$ROOT/scripts/agents/tap.sh"
tap_begin "tests/test_herdr_apv.sh"
TMP=$(mktemp -d); tap_at_exit 'rm -rf "$TMP"'

export XDG_STATE_HOME="$TMP/state" BK_STATE_DIR="$TMP/hook" PYTHONPYCACHEPREFIX="$TMP/pycache"
mkdir -p "$BK_STATE_DIR"
STORE="$XDG_STATE_HOME/bk/supervisor"
apv() { python3 "$ROOT/lib/herdr_apv.py" "$@"; }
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

# Sin supervisor: vos y el supervisor, 0/3 slots
code=0; out=$(trap - ERR; apv) || code=$?
[ "$code" = 0 ] && [ "$(printf '%s' "$out" | q '([n["id"] for n in d["nodes"]], d["slots"], d["error"], N["you"]["line"])')" = "(['you', 'sup'], [0, 3], None, 'nada te espera')" ]
tap_check $? "apv sin supervisor: dos nodos, 0/3 slots y nada te espera" "$out"

# Un estado de prueba: dos planes reservados y uno pendiente; la sesión de #38 te pregunta según el hook
mkdir -p "$STORE"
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
            "model_id": model, "harness": "claude-code", "role": role, "worktree": f"/wt/{num}"}
def lease(status, sid=None, started=None, beat=None, stale=None, ended=None):
    run = started is not None
    return {"status": status, "pid": 4242 if run else None, "process_start": "x" if run else None,
            "session_id": sid if run else None, "started_at": iso(started) if run else None,
            "last_heartbeat_at": iso(beat) if run else None, "stale_at": iso(stale) if stale is not None else None,
            "ended_at": iso(ended) if ended is not None else None}
a = [asg(38, model="anthropic/haiku"), asg(39), asg(40), asg(66, "reviewer", "pr", "codex", "openai/gpt-5.5")]
c = [asg(42)]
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
     "leases": {c[0]["lease_id"]: lease("completed", "sid-done", 25, 6, ended=5)}},
    {"plan": {"schema": "bk.supervisor-plan.v1", "run_id": rp, "assignments": p}, "status": "pending",
     "created_at": iso(2), "approved_at": None, "closed_at": None, "queue_reason": None},
]
json.dump({"schema": "bk.supervisor.v1", "plans": plans}, open(os.path.join(store, "state.json"), "w"))
ev = {"v": 1, "event_id": u(), "ts": iso(19), "kind": "plan.reserved", "run_id": ra, "assignment_count": 4,
      "implementer_count": 3, "priority": "normal", "reason_code": "human_approved"}
open(os.path.join(store, "events.jsonl"), "w").write(json.dumps(ev) + "\n")
json.dump({"pane": "t7", "state": "waiting", "wait": "question", "tool": "AskUserQuestion", "ts": time.time() - 60},
          open(os.path.join(hook, "sid-ask.json"), "w"))
json.dump({"ids": {"a": [x["lease_id"] for x in a], "c": c[0]["lease_id"], "ra": ra, "rp": rp}},
          open(os.path.join(store, "ids.json"), "w"))
PY
IDS=$(cat "$STORE/ids.json")
id() { printf '%s' "$IDS" | q "$1"; }
L38="lease-$(id 'd["ids"]["a"][0]')"; L39="lease-$(id 'd["ids"]["a"][1]')"; L40="lease-$(id 'd["ids"]["a"][2]')"
L66="lease-$(id 'd["ids"]["a"][3]')"; L42="lease-$(id 'd["ids"]["c"]')"; PA="plan-$(id 'd["ids"]["ra"]')"; PP="plan-$(id 'd["ids"]["rp"]')"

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

# Si el hook dice que trabaja, ya no te pregunta
python3 -c 'import json,sys; p=sys.argv[1]; d=json.load(open(p)); d["state"]="working"; json.dump(d, open(p,"w"))' "$BK_STATE_DIR/sid-ask.json"
out=$(trap - ERR; apv | q 'N["'"$L38"'"]["state"]') || true
[ "$out" = working ]
tap_check $? "apv: con el hook en working, el lease running trabaja" "$out"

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
const { layout, edges, fit, splitLabel, providerColor } = new Function('View', src + '\nreturn { layout, edges, fit, splitLabel, providerColor };')(class {});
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
const two = [{ id: 'x', parent: null, col: 0 }, { id: 'y', parent: 'x', col: 1, edge: { text: '19:24 aprobaste el plan' } }];
const g2 = layout(two), lbl = edges(two, g2.pos, g2.kids).find((e) => e.child === 'y');
assert.equal(lbl.label, '19:24', 'la línea lleva solo la hora');
const lone = layout([{ id: 'x', parent: 'nadie', col: 3 }]);
assert.ok(lone.pos.x, 'un nodo sin padre igual se ubica');
const roomy = fit(2, 1000, 800);
assert.equal(roomy.w, 230, 'con pocas hojas, cajas anchas hasta el tope');
assert.ok(roomy.level > 84 && roomy.level <= 130, 'con alto de sobra, niveles más altos, con tope');
assert.deepEqual(fit(8, 600, 300), { w: 150, level: 84 }, 'con poco lugar, los mínimos');
const wide = layout(nodes, 200, 100, 1200);
assert.ok(wide.pos.a.x > 14 && wide.pos.b.x + 200 < 1200 - 14, 'si sobra ancho, el árbol queda centrado');
assert.equal(wide.pos.b.x - wide.pos.a.x, 218, 'las columnas usan el ancho calculado');
assert.deepEqual(splitLabel('lease reservado'), { at: '', what: 'lease reservado' }, 'sin hora, la línea no lleva nada');
const th = { ansi11: 'naranja', ansi2: 'verde', ansi4: 'azul', dim: 'gris' };
assert.deepEqual(['claude', 'codex', 'agy', 'unknown'].map((p) => providerColor(th, p)), ['naranja', 'verde', 'azul', 'gris'],
  'la etiqueta del modelo toma el color de su proveedor; uno desconocido, gris');
process.stdout.write('ok');
JS
) || true
[ "$out" = ok ]
tap_check $? "apv.js: el árbol vertical ubica hojas, padres, barras, tramos y horas; el color de cada proveedor" "$out"

tap_done
