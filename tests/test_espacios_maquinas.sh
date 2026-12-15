#!/usr/bin/env bash
# Identificar cada espacio por <nombre>@<hostname> entre máquinas (ADR-001 D4 y D5, issue #26):
# - clave <nombre>@<hostname> también para los locales, y nombre#2@<hostname> para repetidos;
# - con el Herdr falso de dos máquinas, el mismo proyecto en las dos son dos filas distintas y en la barra el
#   espacio remoto aparece con su máquina (@mac) y el local sin @;
# - al leer una lista vieja (clean), las claves sin @ pasan a <nombre>@<hostname propio>, y las claves con alias
#   (<nombre>@<alias>) pasan a <nombre>@<host> si esa máquina está conectada (no si está desconectada);
# - espacios cerrados, bk.project, colisión de id entre máquinas, bk-menu y el diálogo de editar siguen andando.
set -u
HERE="$(cd "$(dirname "$0")" && pwd)"; ROOT="$(dirname "$HERE")"
# shellcheck disable=SC1091
. "$ROOT/scripts/agents/tap.sh"
tap_begin "tests/test_espacios_maquinas.sh"
TMP=$(mktemp -d); TMP=$(cd "$TMP" && pwd -P)
# shellcheck disable=SC2016
tap_at_exit 'rm -rf "$TMP"'
hosts_raw=""; model_json=""; ui_json=""; v=""

unset TMUX TMUX_PANE HC_TERMINAL_ID ORCA_TERMINAL_HANDLE BK_BACKEND BK_ACCOUNT BK_ACCOUNT_CLAUDE BK_TASK_DIR BK_PROJECT BK_WS_NAME \
      WORKTREE_LOCK_AGENT WORKTREE_LOCK_PID HERDR_APP_HOME BK_HD_IDS_LOCK
export BK_BACKEND=tmux   # su backend, no el de por defecto (lib/checks.sh corre con BK_TEST_STRICT=1, #150)
export HOME="$TMP/home" XDG_STATE_HOME="$TMP/state" XDG_CACHE_HOME="$TMP/cache" XDG_CONFIG_HOME="$TMP/config"
export HD_FAKE="$TMP/hd" BK_HOSTNAME="omarchy"
mkdir -p "$HOME" "$TMP/bin" "$HD_FAKE"

cat >"$TMP/bin/herdr-app" <<EOF
#!/bin/sh
exec python3 "$HERE/herdr_fake.py" app "\$@"
EOF
cat >"$TMP/bin/hc" <<EOF
#!/bin/sh
exec python3 "$HERE/herdr_fake.py" hc "\$@"
EOF
printf '#!/bin/sh\nexit 1\n' >"$TMP/bin/tmux"
chmod +x "$TMP/bin/herdr-app" "$TMP/bin/hc" "$TMP/bin/tmux"
export PATH="$TMP/bin:$PATH" BK_HERDR_APP="$TMP/bin/herdr-app" BK_HC="$TMP/bin/hc"

# Dos máquinas en Herdr: "mac" conectada (su hostname real es "macbook-de-lu") y "nas" desconectada ("nas-host")
printf 'mac connected macbook-de-lu\nnas disconnected nas-host\n' >"$HD_FAKE/machines"

# El mismo proyecto "abra" abierto en las dos máquinas en el Herdr falso
tap_run _ 0 "$TMP/bin/herdr-app" "do" space.new '{"name":"abra","tab":"chat","folder":"/home/yo/abra","argv":["claude"]}'
tap_run _ 0 "$TMP/bin/herdr-app" "do" space.new '{"name":"abra","tab":"chat","folder":"/Users/lu/abra","machine":"mac","argv":["claude"]}'
# Ajustar el id remoto al formato de Herdr (<máquina>/<id>) en state.json
cat >"$TMP/fix_state.py" <<'PY'
import json, os
p = os.path.join(os.environ["HD_FAKE"], "state.json")
st = json.load(open(p))
st["spaces"][1]["id"] = "mac/sp2"
json.dump(st, open(p, "w"))
PY
tap_run _ 0 python3 "$TMP/fix_state.py"

# --- 1: bk _espacios hosts con el Herdr falso de dos máquinas ---
tap_run hosts_raw 0 "$ROOT/bin/bk" _espacios hosts
[ "$hosts_raw" = '{"host": "omarchy", "hosts": {"mac": "macbook-de-lu"}}' ]
tap_check $? "bk _espacios hosts informa el hostname propio y el host de las máquinas conectadas" "$hosts_raw"

# --- 2: modelo puro (espacios.js): claves, repetidos, lectura de listas viejas, cerrados y renombre ---
cp "$ROOT/herdr/mods/agentes/espacios.js" "$TMP/espacios.mjs"
cat >"$TMP/test_model.mjs" <<'JS'
const E = await import(process.argv[2]);
const hosts = { host: 'omarchy', hosts: { mac: 'macbook-de-lu' } };
const sp = (id, name, extra = {}) => ({ id, name, folder: `/p/${name}`, machine: null, ...extra });
const draw = (st, spaces, h = hosts) => E.view(st, spaces, h).map((r) => r.kind === 'carpeta'
  ? `${r.c.nombre}[${r.filas.map((f) => (f.s ? '' : '~') + f.key).join(' ')}]` : (r.s ? '' : '~') + r.key).join(' ');

// Claves directas y repetidos
const kLocal = E.keyOf(sp('s1', 'abra'), hosts);
const kRem = E.keyOf(sp('mac/s1', 'abra', { machine: 'mac' }), hosts);
const dup = [
  sp('m1', 'mobile'),
  sp('m2', 'mobile'),
  sp('mac/m1', 'mobile', { machine: 'mac' }),
  sp('mac/m2', 'mobile', { machine: 'mac' }),
];
const dupSt = E.sync(E.clean(null, hosts), dup, new Map(), hosts);
const dupKeys = draw(dupSt, dup);
const dupQuiet = E.sync(dupSt, dup, new Map(), hosts) === dupSt;

// Lectura (clean) de una lista vieja: sin @ pasa a @omarchy; @mac pasa a @macbook-de-lu; @nas (desconectada) queda @nas
const oldRaw = {
  v: 1,
  raiz: ['c:c1', 'e:suelto', 'e:remoto@mac', 'e:apagado@nas'],
  carpetas: {
    c1: { nombre: 'Trabajo', color: 'ansi4', imagen: null, miembros: ['abra', 'mobile#2', 'abra@mac'] },
  },
  espacios: {
    abra: { color: 'ansi3', imagen: 'mods/bk-agentes/logos/a.png', carpeta: '/p/abra', id: 's1', maquina: null, fijo: true },
    'mobile#2': { color: null, imagen: null, carpeta: '/p/mobile-2', id: 'm2', maquina: null, fijo: true },
    'abra@mac': { color: 'ansi2', imagen: null, carpeta: '/Users/lu/abra', id: 'mac/s1', maquina: 'mac', fijo: true },
    suelto: { color: null, imagen: null, carpeta: '/p/suelto', id: 's9', maquina: null, fijo: true },
    'remoto@mac': { color: 'ansi5', imagen: null, carpeta: '/Users/lu/remoto', id: 'mac/s9', maquina: 'mac', fijo: true },
    'apagado@nas': { color: 'ansi6', imagen: null, carpeta: '/srv/apagado', id: 'nas/s1', maquina: 'nas', fijo: true },
  },
};
const cleaned = E.clean(oldRaw, hosts);

// Cerrados en carpeta: el local fijo queda como ~abra@omarchy; el remoto fijo (abra@macbook-de-lu) no se muestra cerrado
const closedView = draw(cleaned, []);

// Worktree nuevo con bk.project se ubica debajo de su proyecto en la misma máquina
const withAbra = [sp('s1', 'abra'), sp('s4', 'abra-fix')];
const baseSt = E.move(E.createFolder(E.sync(E.clean(null, hosts), [sp('s1', 'abra')], new Map(), hosts), 'c1', 'Trabajo'), 'e:abra@omarchy', { dentro: 'c1' });
const wtSt = E.sync(baseSt, withAbra, new Map([['s4', 'abra']]), hosts);
const wtView = draw(wtSt, withAbra);

// Un espacio nuevo local con id "sp1" no renombra ni roba el lugar de un espacio cerrado de otra máquina que también tenía id "sp1"
const crossInit = {
  v: 1,
  raiz: ['c:c1'],
  carpetas: { c1: { nombre: 'Remota', color: null, imagen: null, miembros: ['abra@macbook-de-lu'] } },
  espacios: { 'abra@macbook-de-lu': { color: 'ansi3', imagen: null, carpeta: '/Users/lu/abra', id: 'sp1', maquina: 'macbook-de-lu', fijo: true } },
};
const crossAfter = E.sync(E.clean(crossInit, hosts), [sp('sp1', 'otro')], new Map(), hosts);

console.log(JSON.stringify({
  keys: `${kLocal} ${kRem}`,
  dupKeys,
  dupQuiet,
  cleanedRaiz: cleaned.raiz,
  cleanedMembers: cleaned.carpetas.c1.miembros,
  cleanedLook: [cleaned.espacios['abra@omarchy']?.color, cleaned.espacios['abra@omarchy']?.imagen, cleaned.espacios['abra@macbook-de-lu']?.color, cleaned.espacios['apagado@nas']?.color],
  closedView,
  wtView,
  crossPreserved: Boolean(crossAfter.espacios['abra@macbook-de-lu']) && Boolean(crossAfter.espacios['otro@omarchy']),
}));
JS

tap_run model_json 0 node "$TMP/test_model.mjs" "$TMP/espacios.mjs"

tap_run v 0 jq -r '.keys' <<<"$model_json"
[ "$v" = "abra@omarchy abra@macbook-de-lu" ]
tap_check $? "keyOf usa <nombre>@<hostname> para espacios locales y el host real para remotos" "$v"

tap_run v 0 jq -r '"\(.dupKeys)|\(.dupQuiet)"' <<<"$model_json"
[ "$v" = "mobile@omarchy mobile#2@omarchy mobile@macbook-de-lu mobile#2@macbook-de-lu|true" ]
tap_check $? "nombres repetidos en cada máquina usan nombre#2@<hostname> y quedan estables en sync" "$v"

tap_run v 0 jq -c '.cleanedRaiz' <<<"$model_json"
[ "$v" = '["c:c1","e:suelto@omarchy","e:remoto@macbook-de-lu","e:apagado@nas"]' ]
tap_check $? "clean convierte claves sin @ a locales, alias conectados a su host y deja intacta la desconectada" "$v"

tap_run v 0 jq -c '[.cleanedMembers, .cleanedLook]' <<<"$model_json"
[ "$v" = '[["abra@omarchy","mobile#2@omarchy","abra@macbook-de-lu"],["ansi3","mods/bk-agentes/logos/a.png","ansi2","ansi6"]]' ]
tap_check $? "clean convierte miembros de carpetas y conserva color e imagen de cada fila vieja" "$v"

tap_run v 0 jq -r '.closedView' <<<"$model_json"
[ "$v" = "Trabajo[~abra@omarchy ~mobile#2@omarchy]" ]
tap_check $? "en una carpeta los cerrados fijos locales siguen visibles y los remotos cerrados se ocultan" "$v"

tap_run v 0 jq -r '.wtView' <<<"$model_json"
[ "$v" = "Trabajo[abra@omarchy abra-fix@omarchy]" ]
tap_check $? "un espacio nuevo cae debajo del espacio de su proyecto en la misma máquina" "$v"

tap_run v 0 jq -r '.crossPreserved' <<<"$model_json"
[ "$v" = "true" ]
tap_check $? "un espacio local con el mismo id que uno cerrado de otra máquina no lo renombra" "$v"

# --- 3: barra completa (agentes/main.js, lista.js, editar.js y menu/main.js) contra el Herdr falso de dos máquinas ---
mkdir -p "$TMP/agentes" "$TMP/menu"
for f in "$ROOT"/herdr/mods/agentes/*.js; do
  sed -e 's#"gpui-kit"#"./gpui-kit.mjs"#g' -e 's#"gpui-base"#"./gpui-base.mjs"#g' -e 's#"herdr"#"./herdr.mjs"#g' "$f" >"$TMP/agentes/$(basename "$f")"
done
for f in "$ROOT"/herdr/mods/menu/*.js; do
  sed -e 's#"gpui-kit"#"../agentes/gpui-kit.mjs"#g' -e 's#"gpui-base"#"../agentes/gpui-base.mjs"#g' -e 's#"herdr"#"../agentes/herdr.mjs"#g' "$f" >"$TMP/menu/$(basename "$f")"
done

cat >"$TMP/test_ui.mjs" <<'JS'
import fs from 'node:fs';
import { execFile } from 'node:child_process';
import { promisify } from 'node:util';
const execFileAsync = promisify(execFile);
const [modDir, menuDir, bkBin, appBin] = process.argv.slice(2);

// Estado simulado de Herdr alimentado por herdr_fake.py
const lsOut = (await execFileAsync(appBin, ['ls'])).stdout;
const appSpaces = JSON.parse(lsOut).spaces.map((s, i) => ({
  ...s, branch: 'main', status: 'idle', active: i === 0,
}));

export const state = {
  reg: {},
  store: { 'bk.bin': bkBin },
  spaces: appSpaces,
  machines: [{ name: null, layout: 'ready' }, { name: 'mac', layout: 'ready' }, { name: 'nas', layout: 'unavailable' }],
  props: {},
  opened: [],
  execd: [],
};

const mkEl = () => {
  const me = { h: {}, texts: [], tip: null };
  const p = new Proxy(me, {
    get: (_, key) => {
      if (key === '_me') return me;
      return (...a) => {
        if (key === 'id') { me.id = a[0]; state.reg[a[0]] = me; }
        else if (key === 'tooltip') me.tip = a[0];
        else if (key === 'child') {
          for (const x of a) {
            if (typeof x === 'string') me.texts.push(x);
            else if (x?._me) me.texts.push(...x._me.texts);
          }
        } else if (key === 'children') {
          for (const x of a[0] ?? []) {
            if (typeof x === 'string') me.texts.push(x);
            else if (x?._me) me.texts.push(...x._me.texts);
          }
        } else if (key === 'on_mouse_down' || key === 'on_mouse_up') me.h[`${key}:${a[0]}`] = a[1];
        else if (String(key).startsWith('on_')) me.h[key] = a[0];
        else if (key === 'when' && a[0]) a[1](p);
        return p;
      };
    },
  });
  return p;
};

globalThis.localStorage = { d: {}, getItem(k) { return this.d[k] ?? null; }, setItem(k, v) { this.d[k] = v; }, removeItem(k) { delete this.d[k]; } };

fs.writeFileSync(`${modDir}/gpui-kit.mjs`, `
export class View {}
export const div = globalThis.__mkEl;
export const svg = globalThis.__mkEl;
export const image = globalThis.__mkEl;
`);
fs.writeFileSync(`${modDir}/gpui-base.mjs`, `
export const v_flex = globalThis.__mkEl;
export const h_flex = globalThis.__mkEl;
export const Input = { new: globalThis.__mkEl };
export const InputState = { new: (o = {}) => ({ v: o.value ?? '', h: {}, on(e, f) { this.h[e] = f; }, value() { return this.v; }, set_value(v) { this.v = v; }, focus() {} }) };
`);
fs.writeFileSync(`${modDir}/herdr.mjs`, `
export const spaces = () => globalThis.__state.spaces;
export const machines = () => globalThis.__state.machines;
export const agents = () => [];
export const terminals = () => [];
export const panes = () => [];
export const focused = () => null;
export const run = () => {};
export const theme = () => new Proxy({}, { get: (_, k) => '#' + String(k) });
export const shared = (k) => globalThis.__state.store[k] ?? null;
export const setShared = (k, v) => { globalThis.__state.store[k] = v; };
export const setAgentOrder = () => {};
export const openOverlay = (o) => { globalThis.__state.opened.push(o); };
export const closeOverlay = () => {};
export const props = () => globalThis.__state.props;
export const window = () => ({ platform: 'macos' });
export const layout = () => ({});
export const home = () => '/home/yo';
export const settings = () => ({ zoom: 1 });
export const checking = () => false;
export const keys = () => [];
export const notify = () => {};
export const exec = async (cmd, args, opts) => {
  globalThis.__state.execd.push([cmd, args]);
  if (args?.[0] === '_espacios') return globalThis.__realExec(cmd, args, opts);
  return { code: 0, stdout: '[]', stderr: '' };
};
`);

globalThis.__mkEl = mkEl;
globalThis.__state = state;
globalThis.__realExec = async (cmd, args) => {
  const { stdout, stderr } = await execFileAsync(cmd, args);
  return { code: 0, stdout, stderr };
};

const E = await import(`${modDir}/espacios.js`);
const { default: Agents } = await import(`${modDir}/main.js`);
const M = await import(`${menuDir}/main.js`);

// Lista vieja guardada antes de #26: "abra" local en carpeta Trabajo y "abra@mac" remota con color
state.store[E.KEY] = {
  v: 1,
  raiz: ['c:c1', 'e:abra@mac'],
  carpetas: { c1: { nombre: 'Trabajo', color: null, imagen: null, miembros: ['abra'] } },
  espacios: {
    abra: { color: 'ansi3', imagen: null, carpeta: '/home/yo/abra', id: 'sp1', maquina: null, fijo: true },
    'abra@mac': { color: 'ansi5', imagen: null, carpeta: '/Users/lu/abra', id: 'mac/sp2', maquina: 'mac', fijo: true },
  },
};

const pending = [];
const cx = {
  notify() {},
  stop_propagation() {},
  focus_handle: () => ({ focus() {} }),
  timer: { after() {}, every() {} },
  spawn: (fn) => { const p = Promise.resolve(fn(cx)); pending.push(p); return p; },
};

const view = new Agents();
view.init({}, cx);
view.render(cx);
await Promise.all(pending);
state.reg = {};
view.render(cx);

const saved = state.store[E.KEY];
const localTexts = state.reg['sp-sp1']?.texts ?? [];
const remoteTexts = state.reg['sp-mac/sp2']?.texts ?? [];

// Riel angosto: el tooltip del remoto distingue su máquina
state.reg = {};
view.lista.railSection(new Proxy({}, { get: (_, k) => '#' + String(k) }));
const railTips = [state.reg['sp-sp1']?.tip, state.reg['sp-mac/sp2']?.tip];

// Menú contextual sobre el espacio remoto: usa la clave con hostname
const spaceItems = M.items({ tab: 'space', target: { id: 'mac/sp2' } }, null);
const aspectItem = spaceItems.find((x) => x[0] === 'Color e imagen…');

// Diálogo Editar sobre el espacio local: muestra "abra" sin @omarchy
state.props = { editar: 'e:abra@omarchy', overlay: 'o1' };
const edView = new Agents();
edView.init({}, cx);
state.reg = {};
edView.render(new Proxy({}, { get: (_, k) => '#' + String(k) }));
const editTexts = state.reg['bk-editar']?.texts ?? [];

// Cerrar el espacio local y reabrirlo: se muestra como "abra" (sin @omarchy) y ejecuta bk open con título "Abrir abra"
state.props = {};
state.spaces = state.spaces.filter((s) => s.id !== 'sp1');
state.reg = {};
view.render(cx);
const closedId = 'sp-x-abra@omarchy';
const closedTexts = state.reg[closedId]?.texts ?? [];
state.execd = [];
if (state.reg[closedId]) {
  state.reg[closedId].h['on_mouse_down:left']();
  state.reg[closedId].h['on_mouse_up:left']({}, cx);
}
const reopenCall = state.execd[0] ?? null;

console.log(JSON.stringify({
  savedKeys: Object.keys(saved.espacios).sort(),
  savedFolderMembers: saved.carpetas.c1.miembros,
  localTexts,
  remoteTexts,
  railTips,
  aspectRef: aspectItem?.[2]?.ref ?? null,
  editHasCleanName: editTexts.includes('abra') && !editTexts.includes('abra@omarchy'),
  closedTexts,
  reopenTitle: reopenCall?.[1]?.[4] ?? null,
}));
JS

tap_run ui_json 0 node "$TMP/test_ui.mjs" "$TMP/agentes" "$TMP/menu" "$ROOT/bin/bk" "$TMP/bin/herdr-app"

tap_run v 0 jq -c '[.savedKeys, .savedFolderMembers]' <<<"$ui_json"
[ "$v" = '[["abra@macbook-de-lu","abra@omarchy"],["abra@omarchy"]]' ]
tap_check $? "con dos máquinas en Herdr el mismo proyecto abierto en ambas queda en dos filas con su hostname y migra la lista vieja" "$v"

tap_run v 0 jq -c '[.localTexts, .remoteTexts, .railTips]' <<<"$ui_json"
[ "$v" = '[["A","abra",""],["A","abra","@mac",""],["abra","abra @mac"]]' ]
tap_check $? "en la barra el espacio remoto muestra @<máquina> y el local no lleva sufijo @" "$v"

tap_run v 0 jq -c '[.aspectRef, .editHasCleanName]' <<<"$ui_json"
[ "$v" = '["e:abra@macbook-de-lu",true]' ]
tap_check $? "el menú contextual y el diálogo de editar usan la clave <nombre>@<hostname> y muestran el nombre limpio" "$v"

tap_run v 0 jq -c '[.closedTexts, .reopenTitle]' <<<"$ui_json"
[ "$v" = '[["A","abra"],"Abrir abra"]' ]
tap_check $? "un espacio cerrado local se muestra y se reabre con su nombre sin @hostname" "$v"

tap_done
