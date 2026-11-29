// alt+v: el Agent Progress View. Un árbol acostado de las sesiones con lease del supervisor (ADR-003): vos →
// supervisor → plan (el orquestador, cuando el supervisor lo anote) → implementadores → revisión. Cada línea lleva lo
// último que pasó por ella; la caja elegida muestra su historial a la derecha. Los datos son los de `bk _apv`
// (lib/herdr_apv.py): códigos cerrados del supervisor y el estado del hook de la sesión, nunca texto libre.
// «d» cambia a la escena de ejemplo (bk _apv --demo), para verlo mientras ningún lease pase de reserved.
// Herdr no dibuja curvas: las líneas son divs rectos de 2 px puestos con posición absoluta.

import { View, div } from "gpui-kit";
import { v_flex, h_flex } from "gpui-base";
import { theme, props, closeOverlay, terminals, settings } from "herdr";
import { bk, chips, reveal } from "./kit.js";

const EVERY = 5000;                      // cada cuánto relee
const NODE_W = [88, 150, 150, 130, 140];  // ancho de las cajas por columna
const NODE_H = 46, ROW = 62, ROW_MAX = 110, TOP = 30, PAD = 14, STUB = 12;
const GAP_MIN = 56, GAP_MAX = 150;
const DRAWER = 250;
const COLS = ["vos", "supervisor", "plan", "implementadores", "revisión"];

// Ubica cada nodo: las hojas en filas seguidas, en el orden en que llegan; un padre, a la altura media de sus hijos.
// rowH y top dejan que el árbol llene el alto del panel (render los calcula con fit()).
export function layout(nodes, gap, rowH = ROW, top = TOP) {
  const kids = {}, byId = {};
  for (const n of nodes) { byId[n.id] = n; (kids[n.parent ?? ""] ??= []).push(n); }
  const x = (c) => PAD + NODE_W.slice(0, c).reduce((a, b) => a + b, 0) + c * gap;
  const pos = {};
  let row = 0;
  const place = (n) => {
    const ch = (kids[n.id] ?? []).filter((k) => byId[k.id]);
    let y;
    if (!ch.length) y = top + row++ * rowH + (rowH - NODE_H) / 2;
    else { const ys = ch.map(place); y = (Math.min(...ys) + Math.max(...ys)) / 2; }
    pos[n.id] = { x: x(n.col), y, w: NODE_W[n.col] ?? 140 };
    return y;
  };
  for (const root of kids[""] ?? []) place(root);
  // un nodo cuyo padre no vino (no debería pasar) igual se ve
  for (const n of nodes) if (!pos[n.id]) pos[n.id] = { x: x(n.col), y: top + row++ * rowH + (rowH - NODE_H) / 2, w: NODE_W[n.col] ?? 140 };
  const width = x(4) + NODE_W[4] + PAD, height = top + Math.max(row, 1) * rowH + PAD;
  return { pos, kids, width, height, rows: Math.max(row, 1) };
}

// El alto de cada fila y el margen de arriba para que `rows` filas llenen `avail` px: filas más altas hasta ROW_MAX y,
// si igual sobra, el árbol centrado. Con poco alto, las filas de siempre (ROW) y se recorta abajo.
export function fit(rows, avail) {
  const room = avail - TOP - PAD;
  const rowH = Math.max(ROW, Math.min(ROW_MAX, Math.floor(room / rows)));
  return { rowH, top: TOP + Math.max(0, Math.floor((room - rows * rowH) / 2)) };
}

// "19:24 aprobaste el plan" → la hora y lo que pasó, para ponerlos arriba y abajo de la línea
export function splitLabel(text) {
  const m = /^(\d{1,2}:\d{2}) (.*)$/.exec(text ?? "");
  return m ? { at: m[1], what: m[2] } : { at: "", what: text ?? "" };
}

// Los tramos de cada familia: del padre al tronco, el tronco y del tronco a cada hijo (con su etiqueta encima)
export function edges(nodes, pos, kids) {
  const out = [];
  for (const p of nodes) {
    const ch = (kids[p.id] ?? []).filter((k) => pos[k.id]);
    if (!ch.length) continue;
    const P = pos[p.id], cy = P.y + NODE_H / 2, trunk = P.x + P.w + STUB;
    out.push({ kind: "h", x: P.x + P.w, y: cy, len: STUB });
    const ys = ch.map((k) => pos[k.id].y + NODE_H / 2).concat(cy);
    const top = Math.min(...ys), bot = Math.max(...ys);
    if (bot - top > 1) out.push({ kind: "v", x: trunk, y: top, len: bot - top });
    for (const k of ch) {
      const K = pos[k.id];
      out.push({ kind: "h", x: trunk, y: K.y + NODE_H / 2, len: K.x - trunk, label: k.edge?.text ?? "", tone: k.edge?.tone ?? "", child: k.id });
    }
  }
  return out;
}

export default class Apv extends View {
  init(_p, cx) {
    this.data = null;
    this.error = null;
    this.demo = false;
    this.sel = null;
    this.width = 1200;
    this.height = 700;
    this.handle = cx.focus_handle();
    cx.timer.after(30, () => this.handle.focus?.());
    this.load(cx);
    cx.timer.every(EVERY, (cx) => this.load(cx));
  }

  load(cx) {
    cx.spawn(async (cx) => {
      try {
        this.data = await bk(["_apv", ...(this.demo ? ["--demo"] : [])], { json: true, timeout: 15000 });
        this.error = this.data.error ?? null;
      } catch (e) { this.error = String(e?.message ?? e); }
      const ids = (this.data?.nodes ?? []).map((n) => n.id);
      if (!ids.includes(this.sel)) this.sel = this.pickFirst();
      cx.notify();
    });
  }

  // Arranca en lo que más te necesita: lo que te pregunta, después lo trabado, después vos
  pickFirst() {
    const ns = this.data?.nodes ?? [];
    return (ns.find((n) => n.state === "ask" && n.id !== "you") ?? ns.find((n) => n.state === "stale") ?? ns[0])?.id ?? null;
  }

  close() {
    if (this.closed) return;
    this.closed = true;
    closeOverlay(props().overlay);
  }

  node(id) { return (this.data?.nodes ?? []).find((n) => n.id === id) ?? null; }

  // Flechas: ← al padre, → al primer hijo, ↑/↓ al de arriba o abajo en la misma columna
  move(k) {
    const ns = this.data?.nodes ?? [], cur = this.node(this.sel);
    if (!cur) return;
    const { pos } = this.geo;
    if (k === "left" && cur.parent) this.sel = cur.parent;
    else if (k === "right") { const c = ns.find((n) => n.parent === cur.id); if (c) this.sel = c.id; }
    else if (k === "up" || k === "down") {
      const same = ns.filter((n) => n.col === cur.col).sort((a, b) => pos[a.id].y - pos[b.id].y);
      const i = same.findIndex((n) => n.id === cur.id) + (k === "down" ? 1 : -1);
      if (same[i]) this.sel = same[i].id;
    }
  }

  terminalOf(n) {
    return n?.pane ? terminals().find((t) => t.address === n.pane && t.state === "live") ?? null : null;
  }

  onKey(e, cx) {
    const k = e.key, m = e.modifiers;
    if (k === "escape") return this.close();
    if (["left", "right", "up", "down"].includes(k)) this.move(k);
    else if (k === "d" && !m.control) { this.demo = !this.demo; this.sel = null; this.load(cx); }
    else if (m.control && k === "r") this.load(cx);
    else if (k === "enter") { const term = this.terminalOf(this.node(this.sel)); if (term) { this.close(); reveal(term); return; } }
    else return;
    cx.stop_propagation();
    cx.notify();
  }

  color(t, s) {
    return { working: t.working, ask: t.blocked, stale: t.ansi3, done: t.done, idle: t.idle, human: t.ansi6 }[s] ?? t.dim;
  }

  box(t, n, P) {
    const on = n.id === this.sel, c = this.color(t, n.state);
    const dot = div().size(7).flex_none().rounded_full().bg(c).when(n.state === "working", (el) => el.loop("opacity", { from: 1, to: 0.3, period: 1600 }));
    return v_flex().id(`apv-${n.id}`).absolute().left(P.x).top(P.y).w(P.w).h(NODE_H).px(8).justify_center().gap(2)
      .rounded(7).border_1().bg(n.state === "idle" && n.col > 2 ? t.background : t.surface ?? t.background)
      .border_color(on ? t.foreground : n.state === "ask" ? t.blocked : n.state === "stale" ? t.ansi3 : t.border)
      .when(n.state === "stale" && !on, (el) => el.border_dashed())
      .cursor_pointer().hover((s) => s.border_color(on ? t.foreground : t.muted))
      .on_click((_e, cx) => { if (this.sel === n.id) { const term = this.terminalOf(n); if (term) { this.close(); reveal(term); return; } } this.sel = n.id; cx.notify(); })
      .child(h_flex().gap(6).items_center().text_size(12).font_semibold().text_color(t.foreground)
        .child(dot).child(div().min_w(0).truncate().child(n.title))
        .when(Boolean(n.small), (el) => el.child(div().flex_1()).child(div().flex_none().text_size(10).text_color(t.dim).child(n.small))))
      .child(div().truncate().text_size(10.5).text_color(n.state === "ask" ? t.blocked : t.muted).child(n.line ?? ""));
  }

  lines(t, es) {
    const out = [];
    es.forEach((s, i) => {
      const c = s.tone === "hot" ? t.accent : s.tone === "ask" ? t.blocked : s.tone === "warn" ? t.ansi3 : t.border;
      out.push(div().id(`apv-l${i}`).absolute().left(s.kind === "h" ? s.x : s.x - 1).top(s.kind === "h" ? s.y - 1 : s.y)
        .w(s.kind === "h" ? s.len : 2).h(s.kind === "h" ? 2 : s.len).bg(c));
      if (s.label && s.len > 24) {   // la hora arriba de la línea; lo que pasó abajo, en hasta dos renglones
        const { at, what } = splitLabel(s.label);
        if (at) out.push(div().absolute().left(s.x + 5).top(s.y - 15).w(s.len - 9).truncate().text_size(9.5).text_color(t.dim).child(at));
        out.push(div().absolute().left(s.x + 5).top(s.y + 4).w(s.len - 9).max_h(28).overflow_hidden().whitespace_normal()
          .text_size(10).text_color(s.tone ? c : t.muted).child(what));
      }
      if (s.tone === "hot" && s.len > 24) {   // un pulso que va y vuelve por la línea
        out.push(div().absolute().top(s.y - 3).size(6).rounded_full().bg(c).loop("left", { from: s.x, to: s.x + s.len - 6, period: 2200 }));
      }
    });
    return out;
  }

  drawer(t) {
    const n = this.node(this.sel);
    if (!n) return div().p(14).text_size(12).text_color(t.dim).child("Elegí una caja.");
    const term = this.terminalOf(n);
    return v_flex().size_full().p(14).gap(8).min_w(0)
      .child(div().text_size(10).font_semibold().text_color(t.dim).child((n.role ?? "").toUpperCase()))
      .child(h_flex().gap(8).items_center().child(div().size(8).rounded_full().bg(this.color(t, n.state)))
        .child(div().text_size(16).font_bold().text_color(t.foreground).child(n.title))
        .when(Boolean(n.small), (el) => el.child(div().text_size(12).text_color(t.dim).child(n.small))))
      .child(v_flex().gap(2).children((n.meta ?? []).map((m) => div().truncate().text_size(11).text_color(t.muted).child(m))))
      .child(div().text_size(11).text_color(term ? t.accent : t.dim).child(term ? "enter: ir a su terminal" : n.pane === undefined ? "" : "sin terminal enlazada"))
      .child(div().pt(4).text_size(10).font_semibold().text_color(t.dim).child("HISTORIAL"))
      .child(v_flex().gap(7).pl(10).border_l_2().border_color(t.border).children((n.history ?? []).length
        ? n.history.map((h) => v_flex().gap(1)
            .child(div().text_size(10).text_color(t.dim).child(h.at))
            .child(div().text_size(12).text_color(h.tone === "ask" ? t.blocked : h.tone === "warn" ? t.ansi3 : t.foreground).child(h.text))
            .child(div().text_size(9.5).text_color(t.dim).child(h.source)))
        : [div().text_size(12).text_color(t.dim).child("Nada todavía.")]));
  }

  render() {
    const t = theme();
    const nodes = this.data?.nodes ?? [];
    const sum = NODE_W.reduce((a, b) => a + b, 0) + 2 * PAD;
    const gap = Math.max(GAP_MIN, Math.min(GAP_MAX, Math.floor((this.width - DRAWER - 2 * 14 - 12 - 4 - sum) / 4)));
    // el alto del lienzo: el del panel menos el encabezado, el pie, los márgenes y los bordes
    const avail = Math.max(200, this.height - 2 * 14 - 22 - 24 - 2 * 10 - 2);
    const { rowH, top } = fit(layout(nodes, gap).rows, avail);
    this.geo = layout(nodes, gap, rowH, top);
    const es = edges(nodes, this.geo.pos, this.geo.kids);
    const s = this.data?.slots ?? [0, 3];
    const sub = this.data?.demo ? "EJEMPLO · d vuelve a lo real" : `${s[0]}/${s[1]} slots${this.data?.queued ? ` · cola ${this.data.queued}` : ""}`;
    const heads = COLS.map((name, c) => div().absolute().left(this.geo.pos && nodes.length ? PAD + NODE_W.slice(0, c).reduce((a, b) => a + b, 0) + c * gap : 0)
      .top(6).text_size(9.5).font_semibold().text_color(t.dim).child(name.toUpperCase()));
    const empty = nodes.length <= 2 && !this.data?.demo;
    const canvas = div().id("apv-tree").relative().flex_none().w(this.geo.width).h(Math.max(this.geo.height, avail))
      .children([...heads, ...this.lines(t, es), ...nodes.map((n) => this.box(t, n, this.geo.pos[n.id]))])
      .when(empty, (el) => el.child(div().absolute().left(PAD).top(top + rowH + 8).w(520).text_size(12).text_color(t.dim)
        .child("El supervisor no tiene planes con lease. Cuando bk run reserve con el supervisor (#42), cada sesión aparece acá. «d» muestra un ejemplo.")));
    const foot = h_flex().flex_none().h(24).gap(14).items_center().text_size(11).text_color(t.dim)
      .children([["←↑↓→", "moverse"], ["enter", "ir a la terminal"], ["d", this.data?.demo ? "datos reales" : "ejemplo"], ["ctrl-r", "recargar"], ["escape", "cerrar"]]
        .map(([k, w]) => h_flex().gap(6).items_center().child(chips(t, k)).child(w)));
    return v_flex().id("bk-apv").track_focus(this.handle).size_full().p(14).gap(10).bg(t.popover)
      .on_key_down((e, cx) => this.onKey(e, cx))
      .on_size_change((size, cx) => {
        const w = Math.floor(size.width / (settings().zoom ?? 1));
        const h = Math.floor(size.height / (settings().zoom ?? 1));
        if (Math.abs(w - this.width) > 4 || Math.abs(h - this.height) > 4) { this.width = w; this.height = h; cx.notify(); }
      })
      .child(h_flex().flex_none().h(22).gap(8).items_center()
        .child(div().size(8).rounded_full().bg(t.accent))
        .child(div().text_size(13).font_semibold().text_color(t.foreground).child("Agentes en vivo"))
        .child(div().text_size(12).text_color(this.data?.demo ? t.ansi3 : t.dim).child(sub))
        .child(div().flex_1())
        .when(Boolean(this.error), (el) => el.child(div().max_w(420).truncate().text_size(11.5).text_color(t.blocked).child(this.error ?? ""))))
      .child(h_flex().flex_1().min_h(0).gap(12).items_stretch()
        .child(div().id("apv-scroll").flex_1().min_w(0).overflow_hidden().rounded(10).border_1().border_color(t.border).bg(t.background)
          .child(this.data ? canvas : div().p(16).text_size(13).text_color(t.dim).child(this.error ?? "Leyendo…")))
        .child(div().w(DRAWER).flex_none().rounded(10).border_1().border_color(t.border).bg(t.background).overflow_hidden().child(this.drawer(t))))
      .child(foot);
  }
}
