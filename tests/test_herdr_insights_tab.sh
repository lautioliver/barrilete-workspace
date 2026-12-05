#!/usr/bin/env bash
# shellcheck disable=SC2154,SC2319,SC2016  # tap_run asigna por nombre las variables que se leen después (out)
# La pestaña Insights del hub de alt+u (herdr/mods/hub/stats.js, #111): lo que muestra sale de lo que devuelve
# bk _hub insights, sin cuentas propias. Solo node, sin Herdr ni bk: las funciones puras del archivo (el modelo de lo que se
# dibuja, y los pasos del teclado) se evalúan con las piezas de gpui falsas. Los casos con el Herdr falso y los números
# contra bk insights están en tests/test_hub_insights.sh.
set -u
HERE="$(cd "$(dirname "$0")" && pwd)"; ROOT="$(dirname "$HERE")"
# shellcheck disable=SC1091  # tap.sh se carga en tiempo de ejecución
. "$ROOT/scripts/agents/tap.sh"
tap_begin "tests/test_herdr_insights_tab.sh"

# eval_js <expresión JS sobre {insightsModel, step, nextSection, Stats}> → su JSON (una línea)
EVDIR=$(mktemp -d)
EVAL="$EVDIR/eval.mjs"
tap_at_exit "rm -rf '$EVDIR'"
cat >"$EVAL" <<'JS'
import fs from 'node:fs';
const src = fs.readFileSync(process.argv[2], 'utf8')
  .replace(/^import [\s\S]*?;$/gm, '').replace('export default class Stats extends View', 'class Stats extends View');
// los colores se validan como en gpui: un literal #rgb/#rrggbb/#rrggbbaa (el tema falso da #888888 en cada color)
const COLOR = /^#([0-9a-f]{3,4}|[0-9a-f]{6}|[0-9a-f]{8})$/i;
const color = (name) => (c) => { if (typeof c === 'string' && !COLOR.test(c)) throw new Error(`${name}("${c}"): no es un color`); return stub; };
const PAINT = new Set(['bg', 'border_color', 'text_color']);
const stub = new Proxy(function () { return stub; }, {
  get: (_o, k) => k === Symbol.toPrimitive ? () => '' : PAINT.has(k) ? color(k) : k === 'when' ? (c, f) => (c ? f(stub) : stub) : stub,
  apply: () => stub });
const mod = new Function('View', 'div', 'v_flex', 'h_flex', 'theme', 'props', 'closeOverlay', 'bk', 'chips', 'plural',
  src + '\nreturn { insightsModel: typeof insightsModel === "function" ? insightsModel : null, step: typeof step === "function" ? step : null, nextSection: typeof nextSection === "function" ? nextSection : null, rangeArgs: typeof rangeArgs === "function" ? rangeArgs : null, Stats };')(
  class {}, stub, stub, stub, () => new Proxy({}, { get: () => '#888888' }), () => ({}), () => {}, async () => ({}), () => '', (n, a, b) => `${n} ${n === 1 ? a : b}`);
const d = JSON.parse(process.argv[3]);
let res;
try { res = new Function('m', 'd', 'return (' + process.argv[4] + ');')(mod, d); } catch (e) { res = 'error: ' + e.message; }
process.stdout.write(String(JSON.stringify(res)));
JS
js() { node "$EVAL" "$ROOT/herdr/mods/hub/stats.js" "$1" "$2"; }

# lo que devuelve bk _hub insights, con números redondos
FULL='{"state":"ok","filters":{},"range":{"first":"2026-11-10","last":"2026-11-25"},
 "summary":{"events":7,"tokens":{"total":5000000},"cost_usd":12.5,"cost_unpriced_tokens":0,"unpriced_models":[],
   "coverage":{"attributed_tokens":4285000,"unattributed_tokens":715000,"attributed_pct":85.7,"by_quality":{"reported":6,"derived":0,"backfill":1}}},
 "prs":{"merged":2,"tokens_avg":1200000,"cost_avg":4.5,"rounds_avg":1.5,"cost_excluded":0},
 "days":[{"period":"2026-11-24","events":3,"tokens":2000000,"cost_usd":8,"unpriced_tokens":0,"marks":[]},{"period":"2026-11-25","events":4,"tokens":3000000,"cost_usd":4.5,"unpriced_tokens":0,"marks":[]}],
 "models":[{"key":"claude-opus-5-5","events":6,"tokens":4800000,"cost_usd":12.5,"unpriced_tokens":0,"share_pct":96}],
 "roles":[{"key":"implement","events":3,"tokens":3000000,"cost_usd":8,"unpriced_tokens":0,"share_pct":60},{"key":"(sin atribuir)","events":1,"tokens":715000,"cost_usd":null,"unpriced_tokens":715000,"share_pct":14.3}],
 "sessions":[{"key":"aaaaaaaa-A","project":"proj#1","role":"implement","events":2,"tokens":3000000,"cost_usd":8,"unpriced_tokens":0}],
 "unwired":[],"unpriced":[]}'

out=$(js "$FULL" 'm.insightsModel(d).header')
[ "$out" = '"10 nov – 25 nov · 85.7 % de los tokens atribuidos"' ]
tap_check $? "insights: el encabezado dice el rango y la cobertura" "got '$out'"

out=$(js "$FULL" 'm.insightsModel(d).kpis.map((k) => [k.label, k.value])')
[ "$out" = '[["Tokens por PR","1.2M"],["Costo por PR","$4.50"],["Rondas por PR","1.5"],["Tokens","5M"],["Costo ≈ API","$12.50"]]' ]
tap_check $? "insights: los KPIs son tokens, costo y rondas por PR mergeado, y los totales" "got '$out'"

out=$(js "$FULL" 'm.insightsModel(d).series')
[ "$out" = '{"metric":"cost","points":[{"date":"2026-11-24","value":8},{"date":"2026-11-25","value":4.5}]}' ]
tap_check $? "insights: la serie diaria va por costo" "got '$out'"

out=$(js "$(jq -c '.days |= map(.cost_usd = null)' <<<"$FULL")" 'm.insightsModel(d).series.metric')
[ "$out" = '"tokens"' ]
tap_check $? "insights: sin ningún costo en los días, la serie va por tokens" "got '$out'"

out=$(js "$FULL" 'm.insightsModel(d).tables.roles.map((r) => [r.name, r.tokens, r.cost])')
[ "$out" = '[["implement","3M","$8.00"],["(sin atribuir)","715k","N/D"]]' ]
tap_check $? "insights: el desglose por rol muestra el no atribuido y un costo sin tarifa como N/D" "got '$out'"

out=$(js "$FULL" 'm.insightsModel(d).tables.sessions.map((r) => [r.name, r.detail, r.tokens, r.cost])')
[ "$out" = '[["aaaaaaaa","proj#1 · implement","3M","$8.00"]]' ]
tap_check $? "insights: la tabla de sesiones acorta el id y muestra proyecto y rol" "got '$out'"

# estados vacíos
out=$(js '{"state":"empty","summary":{"events":0,"tokens":{"total":0},"cost_usd":0},"days":[],"models":[],"roles":[],"sessions":[],"prs":{"merged":0},"range":{"first":null,"last":null},"unwired":[],"unpriced":[]}' 'm.insightsModel(d).empty')
[ "$out" = '"Sin datos todavía: bk insights ingest los trae de los transcripts."' ]
tap_check $? "insights: sin datos dice cómo traerlos" "got '$out'"

out=$(js "$FULL" 'm.insightsModel(d).empty')
[ "$out" = 'null' ]
tap_check $? "insights: con datos no hay estado vacío" "got '$out'"

out=$(js "$(jq -c '.unwired = ["gemini"] | .unpriced = [{"model":"gpt-6.2-sol","events":1,"tokens":200000}]' <<<"$FULL")" 'm.insightsModel(d).notes')
[ "$out" = '["gemini está en uso y no se ingiere: su consumo no cuenta","Sin tarifa (N/D): gpt-6.2-sol"]' ]
tap_check $? "insights: avisa del proveedor sin instrumentar y de los modelos sin precio" "got '$out'"

out=$(js "$(jq -c '.summary.cost_usd = null | .prs.cost_avg = null' <<<"$FULL")" 'm.insightsModel(d).kpis.map((k) => k.value)')
[ "$out" = '["1.2M","N/D","1.5","5M","N/D"]' ]
tap_check $? "insights: un costo sin tarifa es N/D, nunca \$0.00" "got '$out'"

out=$(js "$(jq -c '.prs = {"merged": 0}' <<<"$FULL")" 'm.insightsModel(d).kpis.slice(0, 3).map((k) => [k.value, k.detail])')
[ "$out" = '[["—","sin PRs mergeados con consumo"],["—","sin PRs mergeados con consumo"],["—","sin PRs mergeados con consumo"]]' ]
tap_check $? "insights: sin PRs mergeados los KPIs por PR dicen que no hay" "got '$out'"

out=$(js "$(jq -c '.prs = {"merged": 0, "in_store": 0}' <<<"$FULL")" 'm.insightsModel(d).kpis[0].detail')
[ "$out" = '"sin PRs en el store: bk insights efficiency --refresh los trae"' ]
tap_check $? "insights: con el store sin PRs la pestaña dice cómo traerlos" "got '$out'"

out=$(js "$(jq -c '.prs = {"merged": 0, "in_store": 3}' <<<"$FULL")" 'm.insightsModel(d).kpis[0].detail')
[ "$out" = '"sin PRs mergeados con consumo"' ]
tap_check $? "insights: con PRs en el store y ninguno con consumo no manda a traerlos" "got '$out'"

out=$(js "$(jq -c '.days[1].cost_usd = null' <<<"$FULL")" 'm.insightsModel(d).series.points.map((p) => p.value)')
[ "$out" = '[8,null]' ]
tap_check $? "insights: un día con tokens y sin tarifa queda null en la serie (el hover dice N/D), no 0" "got '$out'"

out=$(js "$(jq -c '.summary.coverage.attributed_pct = null' <<<"$FULL")" 'm.insightsModel(d).header')
[ "$out" = '"10 nov – 25 nov · sin tokens"' ]
tap_check $? "insights: sin tokens la cobertura no inventa un porcentaje" "got '$out'"

out=$(js "$(jq -c '.filters = {"since":"2026-11-21","project":"proj#2"}' <<<"$FULL")" 'm.insightsModel(d).header')
[ "$out" = '"10 nov – 25 nov · 85.7 % de los tokens atribuidos · proj#2"' ]
tap_check $? "insights: el encabezado nombra el filtro por proyecto" "got '$out'"

# teclado
out=$(js '{}' '[m.step(0, "down", 5), m.step(4, "down", 5), m.step(0, "up", 5), m.step(2, "up", 5), m.step(0, "end", 5), m.step(4, "home", 5), m.step(0, "pagedown", 20), m.step(9, "pageup", 20), m.step(0, "down", 0)]')
[ "$out" = '[1,4,0,1,4,0,5,4,0]' ]
tap_check $? "insights: las flechas, inicio, fin y página mueven la fila sin salirse" "got '$out'"

out=$(js '{}' '[m.step(1, "j", 5), m.step(1, "k", 5)]')
[ "$out" = '[2,0]' ]
tap_check $? "insights: j y k son abajo y arriba" "got '$out'"

out=$(js '{}' '[m.nextSection(0, false), m.nextSection(2, false), m.nextSection(0, true), m.nextSection(1, true)]')
[ "$out" = '[1,0,2,0]' ]
tap_check $? "insights: tab pasa a la lista siguiente y shift-tab a la anterior, dando la vuelta" "got '$out'"

out=$(js '{}' '[m.rangeArgs(0, new Date(2026, 11, 4)), m.rangeArgs(1, new Date(2026, 11, 4)), m.rangeArgs(2, new Date(2026, 11, 4)), m.rangeArgs(2, new Date(2026, 0, 3))]')
[ "$out" = '[[],["--since","2026-11-05"],["--since","2026-11-28"],["--since","2025-12-28"]]' ]
tap_check $? "insights: f cambia el rango; el filtro es --since, con el día local inclusivo" "got '$out'"

# la vista se dibuja entera con datos (las filas de las listas, con y sin la fila elegida): gpui rechaza un color que no
# sea del tema o un literal #…, y «transparent» tiraba la pestaña («This view could not be re-rendered»)
out=$(js "$FULL" '(() => { const v = Object.create(m.Stats.prototype); Object.assign(v, { data: d, error: null, loading: false, hover: null, section: 0, sel: [0, 0, 0], range: 0, handle: {} }); v.render(); return "ok"; })()')
[ "$out" = '"ok"' ]
tap_check $? "insights: la vista se dibuja con datos y solo usa colores que gpui acepta" "got '$out'"

tap_done
