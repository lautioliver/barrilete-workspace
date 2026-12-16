#!/usr/bin/env bash
# «Cerrar chats y terminales» (herdr/mods/cerrar con props { many: true }): qué entra en la lista (closable()), que
# nada empieza marcado, marcar y cerrar varios juntos, y quién lo abre (alt+k, ctrl+shift+x de Sesiones y de Agentes).
# En node, con Herdr y GPUI falsos: anota qué comandos correría, no cierra nada.
set -u
HERE="$(cd "$(dirname "$0")" && pwd)"; ROOT="$(dirname "$HERE")"
. "$ROOT/scripts/agents/tap.sh"
tap_begin "tests/test_herdr_cerrar_varios.sh"
command -v node >/dev/null || tap_skip_all "sin node"

# Cada chequeo imprime «ok <nombre>» o «no <nombre>: <por qué>»; un error de node deja todos sin su «ok»
c=0; out=$(trap - ERR; node --input-type=module - "$ROOT" 2>&1 <<'JS'
import fs from 'node:fs';
const root = process.argv[2];
const say = (name, fn) => { try { const why = fn(); console.log(why ? `no ${name}: ${why}` : `ok ${name}`); } catch (e) { console.log(`no ${name}: ${e.message}`); } };
const eq = (a, b) => (JSON.stringify(a) === JSON.stringify(b) ? '' : `${JSON.stringify(a)} != ${JSON.stringify(b)}`);
const load = (path, cls, names, ret) => {
  const src = fs.readFileSync(`${root}/${path}`, 'utf8').replace(/^import [\s\S]*?;$/gm, '')
    .replace(`export default class ${cls}`, `class ${cls}`).replace(/^export /gm, '');
  return (deps) => new Function(...names, `${src}\nreturn ${ret};`)(...names.map((k) => deps[k]));
};
const node = () => {
  const o = { $id: null, $kids: [], $click: null, $key: null };
  const p = new Proxy(o, { get: (x, k) => {
    if (typeof k === 'string' && k.startsWith('$')) return x[k];
    return (...a) => {
      if (k === 'id') x.$id = a[0];
      else if (k === 'child') x.$kids.push(a[0]);
      else if (k === 'children') x.$kids.push(...a[0]);
      else if (k === 'when' && a[0]) a[1](p);
      else if (k === 'on_click') x.$click = a[0];
      else if (k === 'on_key_down') x.$key = a[0];
      return p;
    };
  } });
  return p;
};
const walk = (x, out = []) => { if (x && x.$kids) { out.push(x); for (const k of x.$kids) walk(k, out); } return out; };
const text = (x) => walk(x).flatMap((y) => y.$kids).filter((k) => typeof k === 'string');
const byId = (x, id) => walk(x).find((y) => y.$id === id);

let TERMS = [], PANES = [], AGENTS = [], PROPS = {}, calls = [], execs = [], closed = [], notes = [];
const term = (address, labels = {}, extra = {}) => ({ address, state: 'live', labels, ...extra });
const herdr = {
  View: class {}, div: node, svg: node, v_flex: node, h_flex: node,
  agents: () => AGENTS, terminals: () => TERMS, panes: () => PANES, spaces: () => [{ id: 's1', name: 'Uno', tabs: [] }],
  run: (...a) => calls.push(a), exec: async (...a) => { execs.push(a); return { code: 0, stdout: '{"open":[]}' }; },
  props: () => PROPS, closeOverlay: (id) => closed.push(id), openOverlay: () => {}, theme: () => new Proxy({}, { get: () => '#000000' }),
  notify: (x) => notes.push(x), shared: () => null,
  ICONS: '', PROSE: '', WORD: { blocked: 'te espera', done: 'listo', working: 'trabajando', idle: 'quieto' },
  ago: (ms) => `${Math.round(ms / 60000)}min`, ids: () => new Map(), said: (x) => x ?? '', mark: (_t, s) => `[${s}]`, keycap: () => '#',
};
const C = load('herdr/mods/cerrar/main.js', 'Cerrar', Object.keys(herdr), '{ Cerrar, closable, SIZE }')(herdr);
const reset = () => { calls = []; execs = []; closed = []; notes = []; };
const now = Date.now();

// ---------- qué entra ----------
const all = [
  term('chat-w', { 'bk.kind': 'chat', 'herdr.space': 's1' }, { status_ms: now - 5 * 60000 }),
  term('chat-b', { 'bk.kind': 'chat' }, { status_ms: now - 50 * 60000 }),
  term('chat-d', { 'bk.kind': 'chat' }, { status_ms: now - 30 * 60000 }),
  term('shell', {}, { status_ms: now - 10 * 60000 }),
  term('chat-i', { 'bk.kind': 'chat' }, { status_ms: now - 90 * 60000 }),
  term('agente', { 'bk.kind': 'agent', 'bk.win': 'w7' }),
  term('piola', { 'bk.kind': 'ayuda' }),
  term('sub', {}, { parent: 'chat-w' }),
  term('fijado', { 'herdr.pinned': 'true' }),
  term('muerta', {}, { state: 'dead' }),
  term('bloque', {}),
];
const allPanes = ['chat-w', 'chat-b', 'chat-d', 'shell', 'chat-i', 'agente', 'piola', 'sub', 'fijado', 'muerta']
  .map((a, i) => ({ pane: `p-${a}`, tab: `c-${a}`, terminal: a }));
const allAgents = [{ address: 'chat-w', status: 'working' }, { address: 'chat-b', status: 'blocked' }, { address: 'chat-d', status: 'done' }, { address: 'chat-i', status: 'idle' }];
const got = C.closable(all, allAgents, allPanes);
say('closable-excluye', () => ['agente', 'piola', 'sub', 'fijado', 'muerta', 'bloque'].filter((a) => got.includes(a)).join(',') && `entraron: ${got}`);
say('closable-orden', () => eq(got, ['chat-i', 'shell', 'chat-d', 'chat-b', 'chat-w']));

// ---------- el popup ----------
TERMS = all; PANES = allPanes; AGENTS = allAgents;
const cx = { focus_handle: () => ({ focus() {} }), spawn: (f) => f({ notify() {} }), notify() {} };
const open = async () => { PROPS = { many: true, overlay: 'ov' }; reset(); const v = new C.Cerrar(); v.init({}, cx); await Promise.resolve(); await Promise.resolve(); return v; };
let v = await open(), out = v.render();
const key = (k, mod = {}) => out.$key({ key: k, modifiers: mod }, { notify() {} });
say('nada-marcado', () => eq([v.marked(), text(out).includes('Cerrar chats y terminales')], [[], true]));
key('enter');
say('enter-sin-marcados', () => eq([calls, closed], [[], []]));

v = await open(); out = v.render();
key('space'); key('down'); key('down'); key('space');
byId(out, 'cc-chat-b').$click(null, { notify() {} });
out = v.render(); key('enter');
say('cierra-marcados', () => eq(calls.map((c) => c[1].id), ['c-chat-i', 'c-chat-d', 'c-chat-b']) || eq(closed, ['ov']) || (notes[0]?.title === 'Cerré 3 chats y terminales' ? '' : notes[0]?.title));

v = await open(); out = v.render();
key('a');
const allOn = v.marked().length;
key('a');
const allOff = v.marked().length;
key('space'); key('enter', { control: true });
say('a-todos', () => eq([allOn, allOff], [5, 0]));
say('ctrl-enter-no-cierra-todo', () => eq(calls.length, 1));

v = await open(); out = v.render();
const s = text(out).join(' | ');
say('meta', () => (s.includes('chat · Uno · trabajando · 5min') && s.includes('terminal · 10min') ? '' : s));

// Una lista que no entra (listH medido: dos filas): ↓ lleva la vista con la elegida
v = await open(); v.listH = 100; out = v.render();
const shownIds = () => walk(out).map((x) => x.$id).filter((i) => /^cc-(chat|shell)/.test(i ?? ''));
const first = shownIds();
for (let i = 0; i < 4; i++) { key('down'); out = v.render(); }
const last = shownIds();
say('scroll-sigue', () => eq([first.includes('cc-chat-i'), last.includes('cc-chat-w'), last.includes('cc-chat-i'), v.scroll > 0], [true, true, false, true]));

TERMS = []; v = await open(); out = v.render();
key('down'); key('space'); key('a'); key('enter');
say('vacio', () => (text(out).includes('No hay chats ni terminales abiertos.') ? eq([calls, closed], [[], []]) : text(out).join(' | ')));

// ---------- quién lo abre ----------
const want = [['bk-cerrar', { props: { many: true }, overlay: C.SIZE }]];
let gotos = [];
const P = load('herdr/mods/hub/palette.js', 'Palette', ['div', 'h_flex', 'run', 'openOverlay', 'focused', 'notify', 'Panel', 'rank', 'bk', 'bin', 'launch', 'goto', 'termPopup', 'chips', 'keyOf', 'lit', 'cwd', 'lastLine'],
  'NATIVE')({ Panel: class {}, goto: (...a) => gotos.push(a) });
const entry = P.find((e) => e[0] === 'close-many');
say('paleta', () => { if (!entry) return 'falta la entrada close-many'; entry[6]({}); return eq(gotos, want); });

const sdeps = { div: node, h_flex: node, terminals: () => [], spaces: () => [], panes: () => [], run: () => {}, notify: () => {},
  Panel: class {}, rank: null, bk: null, launch: null, chips: null, lit: null, pill: null, dot: null, ago: null, tilde: null, reveal: null, lastLine: null,
  goto: (...a) => gotos.push(a) };
const S = load('herdr/mods/hub/sessions.js', 'Sessions', Object.keys(sdeps), 'Sessions')(sdeps);
const sv = new S(); sv.confirm = null;
gotos = []; sv.key({ key: 'x', modifiers: { control: true, shift: true } }, null, {});
say('sesiones-ctrl-shift-x', () => eq(gotos, want));

const adeps = { div: node, v_flex: node, h_flex: node, agents: () => [], terminals: () => [], panes: () => [], run: () => {}, hc: null, notify: () => {}, settings: () => ({}),
  Panel: class {}, rank: null, bk: null, chips: null, lit: null, dot: null, ago: null, tilde: null, clean: null, lastLine: null, plural: null, goto: (...a) => gotos.push(a) };
const A = load('herdr/mods/hub/agents.js', 'Agents', Object.keys(adeps), 'Agents')(adeps);
const av = new A(); av.confirm = null; let shut = 0; av.shut = () => shut++;
gotos = []; av.key({ key: 'X', modifiers: { control: true, shift: true } }, { address: 't1' }, {});
const viaShift = [gotos.length, shut];
gotos = []; av.key({ key: 'x', modifiers: { control: true } }, { address: 't1' }, {});
say('agentes-ctrl-shift-x', () => eq([viaShift, [gotos.length, shut]], [[1, 0], [0, 1]]));

const size = (p) => JSON.parse(fs.readFileSync(`${root}/${p}`, 'utf8').match(/const CERRAR = (\{[^}]*\})/)[1].replace(/(\w+):/g, '"$1":'));
say('tamano', () => eq([size('herdr/mods/hub/palette.js'), size('herdr/mods/hub/agents.js')], [C.SIZE, C.SIZE]));
JS
) || c=$?
[ "$c" = 0 ] || out="$out
node salió con $c"
has() { printf '%s\n' "$out" | grep -qx "ok $1"; }
why() { printf '%s\n' "$out" | grep -m1 "^no $1:\|Error" || true; }

has closable-excluye; tap_check $? "varios: sin agentes del kit, ayudante, sub-agentes, fijados, muertas ni terminales sin pane" "$(why closable-excluye)"
has closable-orden; tap_check $? "varios: quietos y terminales primero, después listos, te esperan y trabajando; el más viejo arriba" "$(why closable-orden)"
has nada-marcado; tap_check $? "varios: el popup abre sin nada marcado" "$(why nada-marcado)"
has enter-sin-marcados; tap_check $? "varios: Enter sin marcados no cierra nada" "$(why enter-sin-marcados)"
has cierra-marcados; tap_check $? "varios: espacio o clic marcan y Enter cierra solo los marcados" "$(why cierra-marcados)"
has a-todos; tap_check $? "varios: a marca todos y otra vez los desmarca" "$(why a-todos)"
has ctrl-enter-no-cierra-todo; tap_check $? "varios: ctrl+enter cierra solo los marcados, no todo" "$(why ctrl-enter-no-cierra-todo)"
has meta; tap_check $? "varios: cada fila dice si es chat o terminal, su espacio, su estado y hace cuánto" "$(why meta)"
has scroll-sigue; tap_check $? "varios: con más filas de las que entran, ↓ mueve la vista con la elegida" "$(why scroll-sigue)"
has vacio; tap_check $? "varios: sin chats ni terminales lo dice y las teclas no rompen" "$(why vacio)"
has paleta; tap_check $? "varios: alt+k tiene «Cerrar varios chats y terminales…»" "$(why paleta)"
has sesiones-ctrl-shift-x; tap_check $? "varios: ctrl+shift+x en Sesiones lo abre" "$(why sesiones-ctrl-shift-x)"
has agentes-ctrl-shift-x; tap_check $? "varios: ctrl+shift+x en Agentes lo abre y ctrl+x sigue cerrando uno" "$(why agentes-ctrl-shift-x)"
has tamano; tap_check $? "varios: la paleta y Agentes abren el popup con el tamaño de mod.json" "$(why tamano)"

tap_done
