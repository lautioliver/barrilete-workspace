// El menú del clic derecho de bk (instalado como mods/bk-menu): las mismas opciones que el `menu` de Herdr, en
// castellano, con lugar para el texto y las teclas como en el resto de los paneles. El de Herdr abre a 220 px y
// cortaba los atajos (cmd-shift-c) y "Send right-clicks to pane" (2026-11-15).
// Lo usan el layout bk-lavanda ("terminal_menu": "bk-menu", el clic derecho en una terminal) y la lista de agentes
// (espacios y agentes): props { tab: "pane" | "space", target }. ↑/↓ mueven, Enter corre, Esc cierra. Una opción es [texto, comando, args]; "worktree" abre el diálogo de worktrees de Herdr.
// Las de la lista de espacios (carpetas, orden, color e imagen) llevan el comando "espacios" y cambian el estado de
// espacios.js: tab "space" (un espacio abierto), "closed" (uno cerrado que quedó en su carpeta, target { key }),
// "folder" (target { id }) y "mover" (a qué carpeta va un espacio, target { key }).

import { View, div, svg } from "gpui-kit";
import { v_flex, h_flex } from "gpui-base";
import { run, props, closeOverlay, openOverlay, theme, keys, terminals, spaces, panes, exec, shared, setShared } from "herdr";
import * as E from "./espacios.js";

export const WIDTH = 300;
const ROW = 32, SEP = 9, PAD = 6;
const ICONS = "mods/workspace-chrome/";
const GLYPH = { alt: "⌥", cmd: "⌘", ctrl: "⌃", shift: "⇧", enter: "↵", escape: "esc", tab: "⇥" };

// Dónde está un espacio ahora: la carpeta viva de su primera terminal, o donde se creó
function place(s) {
  const tabs = new Set((s.tabs ?? []).map((c) => c.id));
  return panes().find((p) => tabs.has(p.tab) && p.cwd)?.cwd || s.folder;
}

// El checkout de un espacio: "main" (el del repo), "linked" (un worktree) o null
async function checkout(folder, on) {
  const top = await exec("git", ["rev-parse", "--show-toplevel"], { cwd: folder, on });
  const common = await exec("git", ["rev-parse", "--path-format=absolute", "--git-common-dir"], { cwd: folder, on });
  if (top.code !== 0 || common.code !== 0) return null;
  return common.stdout.trim() === `${top.stdout.trim()}/.git` ? "main" : "linked";
}

// Las opciones de la lista de espacios para una referencia ("e:<clave>" o "c:<id>"): mover, aspecto, subir y bajar
const placing = (ref) => [
  ...(ref.startsWith("e:") ? [["Mover a…", "espacios", { op: "mover", ref }, "folder"]] : []),
  [ref.startsWith("c:") ? "Nombre, color e imagen…" : "Color e imagen…", "espacios", { op: "aspecto", ref }, "square-pen"],
  ["Subir", "espacios", { op: "subir", ref }, "mods/bk-menu/chevron-up"],
  ["Bajar", "espacios", { op: "bajar", ref }, "chevron-down"],
];

// ¿Este chat siguió de otro que sigue abierto (bk.from, sin fijar)? Entonces «Cerrar…» abre bk-cerrar con la cadena
// entera (herdr/mods/cerrar; la misma regla que su chain(), un test las compara). Copia en hub/sessions.js.
export const before = (term, all) => {
  const from = term?.labels?.["bk.from"];
  const old = from && from !== term.address && all.find((x) => x.address === from && x.state === "live");
  return Boolean(old && !old.pinned && !old.labels?.["herdr.pinned"]);
};
const CERRAR = { kind: "dialog", width: 540, height: 400 };   // el SIZE de herdr/mods/cerrar

export function items(p, git) {
  p = p ?? {};
  const tg = p.target ?? {};
  if (p.tab === "closed") {
    return [
      ["Color e imagen…", "espacios", { op: "aspecto", ref: `e:${tg.key}` }, "square-pen"],
      ["Mover a…", "espacios", { op: "mover", ref: `e:${tg.key}` }, "folder"],
      ["Quitar de la lista", "espacios", { op: "quitar", key: tg.key }, "x"],
    ];
  }
  if (p.tab === "folder") return [...placing(`c:${tg.id}`), ["Borrar la carpeta", "espacios", { op: "borrar", id: tg.id }, "x"]];
  if (p.tab === "mover") {
    const h = shared(E.HOSTS), st = E.clean(shared(E.KEY), h), key = E.cleanKey(tg.key, h) ?? tg.key, ref = `e:${key}`, now = E.folderOf(st, key);
    return [
      ...st.raiz.filter((r) => r.startsWith("c:") && r.slice(2) !== now)
        .map((r) => [st.carpetas[r.slice(2)].nombre, "espacios", { op: "a", ref, id: r.slice(2) }, "folder"]),
      ["Carpeta nueva…", "espacios", { op: "nueva", ref }, "folder-plus"],
      ...(now ? [["Sacar de la carpeta", "espacios", { op: "sacar", ref }, "x"]] : []),
    ];
  }
  if (p.tab === "pane") {
    const all = terminals();
    const term = all.find((t) => t.address === tg.terminal);
    const parent = term?.parent && all.find((t) => t.address === term.parent);
    const toProgram = term?.labels?.["herdr.right-click"] === "program";
    // Una terminal fuera de una pestaña (un bloque del layout, una ventana) no tiene pane que dividir ni cerrar
    const tab = panes().find((pane) => pane.pane === tg.pane)?.tab;
    const inTab = Boolean(tab);
    return [
      // Renombrar es el de su pestaña (Herdr pregunta el nombre): lib/names.py lo toma como bk name y no lo pisa
      ...(inTab ? [["Renombrar", "tab.rename", { id: tab }, "square-pen"]] : []),
      ...(inTab ? [
        ["Dividir a la derecha", "pane.split", { direction: "right", pane: tg.pane }, "panel-right"],
        ["Dividir abajo", "pane.split", { direction: "down", pane: tg.pane }, "panel-right"],
        ["Agrandar", "pane.zoom", { pane: tg.pane }, "square"],
      ] : []),
      ...(term ? [toProgram
        ? ["Clic derecho: menú de Herdr", "terminal.right_click", { terminal: term.address, to: "menu" }, "terminal"]
        : ["Clic derecho: al programa", "terminal.right_click", { terminal: term.address, to: "program" }, "terminal"]] : []),
      ...(parent ? [[`Devolver a ${parent.name || parent.address}`, "terminal.park", { terminal: term.address }, "archive"]] : []),
      ...(inTab ? [before(term, all) ? ["Cerrar…", "cadena.close", { terminal: term.address }, "x"] : ["Cerrar", "pane.close", { pane: tg.pane }, "x"]] : []),
    ];
  }
  if (p.tab === "space") {
    const h = shared(E.HOSTS), key = E.keyFor(E.clean(shared(E.KEY), h), spaces(), tg.id, h);
    return [
      ["Renombrar", "space.rename", { id: tg.id }, "square-pen"],
      ...(key ? placing(`e:${key}`) : []),
      ...(git ? [["Worktree nuevo", "worktree", { space: tg.id, action: "new" }, "git-branch"],
        ["Abrir un worktree", "worktree", { space: tg.id, action: "open" }, "git-branch"]] : []),
      ...(git === "linked" ? [["Borrar este worktree", "worktree", { space: tg.id, action: "remove" }, "git-branch"]] : []),
      ["Cerrar", "space.close", { id: tg.id }, "x"],
    ];
  }
  return [["Espacio nuevo", "space.new", {}, "plus"], ["Teclas", "app.help", {}, "terminal"]];
}

// Una raya antes de cerrar o borrar (lo que no tiene vuelta) y antes de "Clic derecho" (otra clase de cosa)
const ends = (it) => it[1].endsWith(".close") || ["borrar", "quitar", "sacar"].includes(it[2]?.op);
const sepBefore = (list, i) => i > 0 && (ends(list[i]) || list[i][1] === "terminal.right_click");

// Una opción de la lista de espacios: cambia el estado (shared "bk.espacios") o abre lo que sigue
export function arrange(a, open = openOverlay) {
  const h = shared(E.HOSTS), st = E.clean(shared(E.KEY), h);
  const ref = a.ref?.startsWith("e:") ? `e:${E.cleanKey(a.ref.slice(2), h) ?? a.ref.slice(2)}` : a.ref;
  const key = a.key ? (E.cleanKey(a.key, h) ?? a.key) : a.key;
  const save = (next) => { if (next !== st) setShared(E.KEY, next); };
  const edit = (r) => open({ mod: "bk-agentes", kind: "popup", width: 340, height: r.startsWith("c:") ? 318 : 268, props: { editar: r } });
  if (a.op === "aspecto") return edit(ref);
  if (a.op === "mover") {
    const target = { key: ref.slice(2) };
    return open({ mod: "bk-menu", kind: "popup", width: WIDTH, height: height(items({ tab: "mover", target })), props: { tab: "mover", target } });
  }
  if (a.op === "nueva") {
    const id = "c" + Date.now().toString(36);
    save(E.move(E.createFolder(st, id, "Carpeta nueva"), ref, { dentro: id }));
    return edit(`c:${id}`);
  }
  // Subir y bajar saltan lo que no se ve (un cerrado suelto), para que un paso sea un lugar a la vista
  const sp = spaces(), seen = new Set(E.view(st, sp, h).flatMap((r) => (r.kind === "carpeta" ? [`c:${r.id}`, ...r.filas.map((f) => `e:${f.key}`)] : [`e:${r.key}`])));
  if (a.op === "subir" || a.op === "bajar") return save(E.nudge(st, ref, a.op === "subir" ? -1 : 1, (r) => seen.has(r)));
  if (a.op === "a") return save(E.move(st, ref, { dentro: a.id }));
  if (a.op === "sacar") return save(E.move(st, ref, { despues: `c:${E.folderOf(st, ref.slice(2))}` }));
  if (a.op === "quitar") return save(E.forget(st, key));
  if (a.op === "borrar") return save(E.removeFolder(st, a.id));
}

// El alto justo para esas opciones
export function height(list) {
  return PAD * 2 + list.length * ROW + list.filter((_, i) => sepBefore(list, i)).length * SEP;
}

// La tecla global de un comando (pane.split:right cuenta para pane.split con { direction: "right" })
export function shortcut(name, args) {
  const value = args && Object.values(args)[0];
  return keys().find((b) => b.section === "global" && (b.action === name || b.action === `${name}:${value}`))?.keys ?? "";
}
export function keyParts(k) {
  if (!k) return [];
  const parts = k.endsWith("--") ? [...k.slice(0, -2).split("-"), "-"] : k.split("-");
  return parts.map((p) => GLYPH[p] ?? (p.length === 1 ? p.toUpperCase() : p));
}

export default class Menu extends View {
  init(_props, cx) {
    this.at = 0;
    this.git = null;
    this.handle = cx.focus_handle();
    this.handle.focus();
    const p = props();
    const space = p?.tab === "space" && spaces().find((s) => s.id === p.target?.id);
    const folder = space && place(space);
    if (folder) cx.spawn(async (cx) => { this.git = await checkout(folder, space.machine).catch(() => null); cx.notify(); });
  }

  choose(i) {
    const it = items(props(), this.git)[i];
    if (!it) return;
    closeOverlay(props()?.overlay);
    if (it[1] === "cadena.close") openOverlay({ mod: "bk-cerrar", ...CERRAR, props: it[2] });
    else if (it[1] === "espacios") arrange(it[2]);
    else if (it[1] === "worktree") openOverlay({ mod: "worktree", kind: "dialog", ...(it[2].action === "open" ? { width: 560, height: 480 } : { width: 440, height: 260 }), props: it[2] });
    else run(it[1], it[2]);
  }

  render() {
    const t = theme();
    const list = items(props(), this.git);
    const danger = (it) => it[1].endsWith(".close") || it[2]?.action === "remove" || it[2]?.op === "borrar";
    // Sin barra de desplazamiento: en el popup el menú queda en una raya de 1 px. El alto lo da quien lo abre (height())
    return v_flex().id("bk-menu").track_focus(this.handle).size_full().min_h(0).p(PAD).bg(t.popover).text_size(12.5)
      .on_key_down((e, cx) => {
        if (e.key === "down") this.at = (this.at + 1) % list.length;
        else if (e.key === "up") this.at = (this.at + list.length - 1) % list.length;
        else if (e.key === "enter") return this.choose(this.at);
        else if (e.key === "escape") return closeOverlay(props().overlay);
        else return;
        cx.notify();
      })
      .children(list.map((it, i) => {
        const on = i === this.at;
        const color = danger(it) ? t.ansi1 ?? t.blocked : t.foreground;
        const caps = keyParts(shortcut(it[1], it[2]));
        return v_flex().flex_none()
          .when(sepBefore(list, i), (el) => el.child(div().mx(8).my(4).h(1).bg(t.border)))
          .child(h_flex().id(`bm-${i}`).h(ROW).px(9).gap(10).rounded(7).items_center().cursor_pointer()
            .when(on, (el) => el.bg(t.selected))
            .hover((s) => s.bg(on ? t.selected : t.hover))
            .on_hover((h, cx) => { if (h && this.at !== i) { this.at = i; cx.notify(); } })
            .on_click(() => this.choose(i))
            .child(svg((it[3].includes("/") ? it[3] : ICONS + it[3]) + ".svg").size(14).flex_none().text_color(danger(it) ? color : on ? t.accent : t.muted))
            .child(div().flex_1().min_w(0).truncate().text_color(color).child(it[0]))
            .child(h_flex().flex_none().gap(3).children(caps.map((c) =>
              div().min_w(18).h(18).px(4).flex().items_center().justify_center().rounded(5).border_1().border_color(t.border)
                .bg(t.raised).text_size(10.5).text_color(t.muted).child(c)))));
      }));
  }
}
