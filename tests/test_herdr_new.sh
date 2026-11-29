#!/usr/bin/env bash
# alt+n (herdr/mods/hub/new.js): parado en un chat, ofrece su resumen y seguir (abre alt+h); Enter sobre un resumen
# listo corre bk chat --desde. Un chat nuevo pregunta el proveedor y corre bk chat … --proveedor P. En node, con Herdr falso: no abre ventanas ni corre bk.
set -eu
ROOT="$(cd "$(dirname "$0")/.." && pwd)"
node --input-type=module - "$ROOT" <<'JS'
import fs from 'node:fs';
import assert from 'node:assert/strict';
const src = fs.readFileSync(`${process.argv[2]}/herdr/mods/hub/new.js`, 'utf8')
  .replace(/^import .*;$/gm, '').replace('export default class New', 'class New');
const el = () => new Proxy({}, { get: (_, k) => (...a) => { if (k === 'when' && a[0]) a[1](el()); return el(); } });
class Panel { constructor() { this.query = ''; this.at = 0; this.setup?.(); } close() { calls.push(['close']); } }
let calls = [], focus = null, live = [];
const New = new Function('div', 'h_flex', 'exec', 'run', 'home', 'focused', 'agents', 'Panel', 'rank', 'bk', 'launch', 'goto',
  'cwd', 'tilde', 'lit', 'pill', 'ago', src + '\nreturn New;')(
  el, el, async () => ({ code: 1 }), (...a) => calls.push(['run', ...a]), () => '/h', () => focus, () => live, Panel,
  (items) => items.map((item) => ({ item, hits: [] })), async () => ({}), (...a) => calls.push(['launch', ...a]),
  (...a) => calls.push(['goto', ...a]), () => '/h/proj', (p) => p, el, el, () => '1d');
const keys = (n) => n.rows().filter((r) => !r.head).map((r) => r.key);

// Parado en un chat: la fila del resumen, segunda (después de Chat nuevo); Enter abre alt+h
focus = { terminal: 't9' }; live = [{ address: 't9' }];
let n = new New();
assert.deepEqual(keys(n).slice(0, 2), ['chat', 'resumen'], 'en un chat: «Resumen de este chat y seguir» después de Chat nuevo');
n.rows().find((r) => r.key === 'resumen').go();
assert.deepEqual(calls, [['goto', 'bk-handoff']], 'la fila del resumen abre alt+h (bk-handoff)');

// En una terminal que no es un chat, o sin terminal: no aparece
focus = { terminal: 't1' }; live = [{ address: 't9' }];
assert.ok(!keys(new New()).includes('resumen'), 'en una terminal común: sin la fila del resumen');
focus = null;
assert.ok(!keys(new New()).includes('resumen'), 'sin terminal en foco: sin la fila del resumen');

// Enter sobre un resumen listo: cierra y corre bk chat --desde <sid>
calls = []; n = new New(); n.handoffs = [{ sid: 'abcdef1234', name: '', project: 'kit', age_min: 5, session: '' }];
n.enter(n.rows().find((r) => r.kind === 'handoff'), { notify() {} });
assert.deepEqual(calls, [['close'], ['launch', 'Seguir desde abcdef12', ['chat', '--desde', 'abcdef1234'], '/h/proj']],
  'Enter sobre un resumen: bk chat --desde con su sid');

// Chat nuevo: no lanza todavía; la lista pasa a ser la de proveedores, Claude primero
const cx = { notify() {}, stop_propagation() {} };
focus = null; calls = []; n = new New();
n.enter(n.rows().find((r) => r.key === 'chat'), cx);
assert.deepEqual(calls, [], 'Chat nuevo: no cierra ni lanza antes de elegir el proveedor');
assert.deepEqual(keys(n), ['prov-cc', 'prov-codex', 'prov-agy', 'prov-cursor'], 'Chat nuevo: ofrece los cuatro proveedores, Claude primero');

// Enter sobre un proveedor: cierra y corre bk chat --proveedor P
n.enter(n.rows().find((r) => r.key === 'prov-codex'), cx);
assert.deepEqual(calls, [['close'], ['launch', 'Chat nuevo', ['chat', '--proveedor', 'codex'], '/h/proj']],
  'Chat nuevo con Codex: bk chat --proveedor codex');

// Chat suelto y con nombre: el proveedor va después de lo que ya pedían
calls = []; n = new New();
n.enter(n.rows().find((r) => r.key === 'suelto'), cx);
n.enter(n.rows().find((r) => r.key === 'prov-agy'), cx);
assert.deepEqual(calls.at(-1), ['launch', 'Chat suelto', ['chat', '--suelto', '--proveedor', 'agy'], '/h/proj'], 'Chat suelto con agy');
calls = []; n = new New(); n.askFor = (a) => a.run('x');
n.enter(n.rows().find((r) => r.key === 'nombre'), cx);
assert.deepEqual(calls, [], 'Chat con nombre: después del nombre todavía no lanza');
n.enter(n.rows().find((r) => r.key === 'prov-cursor'), cx);
assert.deepEqual(calls.at(-1), ['launch', 'Chat x', ['chat', '--nombre', 'x', '--proveedor', 'cursor'], '/h/proj'], 'Chat con nombre con cursor');

// escape con la lista de proveedores vuelve a la de qué crear, sin cerrar
Panel.prototype.onKey = () => calls.push(['super-key']);
calls = []; n = new New();
n.enter(n.rows().find((r) => r.key === 'chat'), cx);
n.onKey({ key: 'escape' }, cx);
assert.ok(keys(n).includes('chat') && !keys(n).includes('prov-cc'), 'escape: vuelve a la lista de qué crear');
assert.deepEqual(calls, [], 'escape con proveedores: ni cierra ni pasa la tecla al panel');
console.log('ok - alt+n: resumen del chat, seguir desde un resumen y proveedor del chat nuevo (13 casos)');
JS
