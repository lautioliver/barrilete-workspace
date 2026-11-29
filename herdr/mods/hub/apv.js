// alt+v: el Agent Progress View. Un árbol vertical de las sesiones con lease del supervisor (ADR-003), de arriba hacia
// abajo: vos, supervisor, plan (el orquestador, cuando el supervisor lo anote), implementadores y revisión. Cada línea
// lleva la hora de lo último que pasó por ella; qué pasó lo dicen la caja y el historial de la caja elegida, a la
// derecha. Los datos son los de `bk _apv` (lib/herdr_apv.py): códigos cerrados del supervisor y el estado del hook de
// la sesión, nunca texto libre. «d» cambia a la escena de ejemplo (bk _apv --demo), para verlo mientras ningún lease
// pase de reserved. Herdr no dibuja curvas: las líneas son divs rectos de 2 px puestos con posición absoluta.

import { View, div } from "gpui-kit";
import { v_flex, h_flex } from "gpui-base";
import { theme, props, closeOverlay, terminals, settings } from "herdr";
import { bk, chips, reveal } from "./kit.js";

const EVERY = 5000;                       // cada cuánto relee
const NODE_H = 46, PAD = 14, TOP = 24;    // TOP: lugar para el nombre del primer nivel
const W_MIN = 150, W_MAX = 230, HGAP = 18; // ancho de las cajas: el que entre, entre esos dos
const LEVEL = 84, LEVEL_MAX = 130;        // alto de cada nivel: crece hasta llenar el panel
const DRAWER = 270;
const LEVELS = ["vos", "supervisor", "plan", "implementadores", "revisión"];
// El color de la etiqueta del modelo, por proveedor (los de lib/supervisor.py PROVIDERS); otro, gris
const PROVIDER = { claude: "ansi11", codex: "ansi2", agy: "ansi4" };

export function providerColor(t, provider) {
  return t[PROVIDER[provider]] ?? t.dim;
}

// El ancho de las cajas y el alto de los niveles para que `leaves` hojas y los 5 niveles llenen el lienzo
export function fit(leaves, availW, availH) {
  const n = Math.max(leaves, 1);
  const w = Math.max(W_MIN, Math.min(W_MAX, Math.floor((availW - 2 * PAD - (n - 1) * HGAP) / n)));
  const level = Math.max(LEVEL, Math.min(LEVEL_MAX, Math.floor((availH - TOP - PAD) / LEVELS.length)));
  return { w, level };
}

// Ubica cada nodo: las hojas en columnas seguidas, en el orden en que llegan; un padre, centrado sobre sus hijos.
// El nivel (col, de 0 a 4) da la altura. El árbol queda centrado en el ancho si sobra lugar.
export function layout(nodes, w = W_MIN, level = LEVEL, availW = 0) {
  const kids = {}, byId = {};
  for (const n of nodes) { byId[n.id] = n; (kids[n.parent ?? ""] ??= []).push(n); }
  const raw = {};
  let slot = 0;
  const place = (n) => {
    const ch = (kids[n.id] ?? []).filter((k) => byId[k.id]);
    let x;
    if (!ch.length) x = slot++ * (w + HGAP);
    else { const xs = ch.map(place); x = (Math.min(...xs) + Math.max(...xs)) / 2; }
    raw[n.id] = x;
    return x;
  };
  for (const root of kids[""] ?? []) place(root);
  for (const n of nodes) if (raw[n.id] === undefined) raw[n.id] = slot++ * (w + HGAP);   // un nodo cuyo padre no vino
  const cols = Math.max(slot, 1), treeW = cols * w + (cols - 1) * HGAP;
  const left = PAD + Math.max(0, Math.floor((availW - 2 * PAD - treeW) / 2));
  const pos = {};
  for (const n of nodes) pos[n.id] = { x: left + raw[n.id], y: TOP + (n.col ?? 0) * level, w };
  return { pos, kids, width: Math.max(availW, treeW + 2 * PAD), height: TOP + (LEVELS.length - 1) * level + NODE_H + PAD, leaves: cols };
}

// "19:24 aprobaste el plan" → la hora y lo que pasó; la línea muestra solo la hora
export function splitLabel(text) {
  const m = /^(\d{1,2}:\d{2}) (.*)$/.exec(text ?? "");
  return m ? { at: m[1], what: m[2] } : { at: "", what: text ?? "" };
}

// Los tramos de cada familia: del padre hacia abajo hasta la barra, la barra y de la barra a cada hijo (con su hora al
// lado). kind "v" es vertical y "h" horizontal; x, y es donde empieza y len cuánto mide.
export function edges(nodes, pos, kids) {
  const out = [];
  for (const p of nodes) {
    const ch = (kids[p.id] ?? []).filter((k) => pos[k.id]);
    if (!ch.length) continue;
    const P = pos[p.id], cx = P.x + P.w / 2, bottom = P.y + NODE_H;
    const top = Math.min(...ch.map((k) => pos[k.id].y)), bus = bottom + Math.floor((top - bottom) / 2);
    out.push({ kind: "v", x: cx, y: bottom, len: bus - bottom });
    const xs = ch.map((k) => pos[k.id].x + pos[k.id].w / 2).concat(cx);
    const l = Math.min(...xs), r = Math.max(...xs);
    if (r - l > 1) out.push({ kind: "h", x: l, y: bus, len: r - l });
    for (const k of ch) {
      const K = pos[k.id];
      out.push({ kind: "v", x: K.x + K.w / 2, y: bus, len: K.y - bus, label: splitLabel(k.edge?.text).at,
                 tone: k.edge?.tone ?? "", child: k.id });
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

  // Flechas: ↑ al padre, ↓ al primer hijo, ←/→ al de al lado en el mismo nivel
  move(k) {
    const ns = this.data?.nodes ?? [], cur = this.node(this.sel);
    if (!cur) return;
    const { pos } = this.geo;
    if (k === "up" && cur.parent) this.sel = cur.parent;
    else if (k === "down") { const c = ns.find((n) => n.parent === cur.id); if (c) this.sel = c.id; }
    else if (k === "left" || k === "right") {
      const same = ns.filter((n) => n.col === cur.col).sort((a, b) => pos[a.id].x - pos[b.id].x);
      const i = same.findIndex((n) => n.id === cur.id) + (k === "right" ? 1 : -1);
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
        .when(Boolean(n.small), (el) => el.child(div().flex_1()).child(div().flex_none().text_size(10).text_color(t.dim).child(n.small)))
        .when(Boolean(n.models?.length), (el) => el.child(div().flex_1()).children(this.tags(t, n.models))))
      .child(div().truncate().text_size(10.5).text_color(n.state === "ask" ? t.blocked : t.muted).child(n.line ?? ""));
  }

  // Las etiquetas del modelo: fondo del color del proveedor, texto del fondo del panel
  tags(t, models) {
    return (models ?? []).map((m) => div().flex_none().px(5).rounded(4).bg(providerColor(t, m.provider))
      .text_size(10).font_semibold().text_color(t.background).child(m.text));
  }

  lines(t, es) {
    const out = [];
    es.forEach((s, i) => {
      const c = s.tone === "hot" ? t.accent : s.tone === "ask" ? t.blocked : s.tone === "warn" ? t.ansi3 : t.border;
      out.push(div().id(`apv-l${i}`).absolute().left(s.kind === "h" ? s.x : s.x - 1).top(s.kind === "h" ? s.y - 1 : s.y)
        .w(s.kind === "h" ? s.len : 2).h(s.kind === "h" ? 2 : s.len).bg(c));
      if (s.label) {   // la hora, al lado del tramo que baja al hijo
        out.push(div().absolute().left(s.x + 6).top(s.y + Math.max(0, s.len / 2 - 7)).text_size(9.5)
          .text_color(s.tone ? c : t.dim).child(s.label));
      }
      if (s.tone === "hot" && s.len > 18) {   // un pulso que baja y sube por el tramo
        out.push(div().absolute().left(s.x - 3).size(6).rounded_full().bg(c).loop("top", { from: s.y, to: s.y + s.len - 6, period: 1800 }));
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
      .when(Boolean(n.models?.length), (el) => el.child(h_flex().gap(4).flex_wrap().children(this.tags(t, n.models))))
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
    // el lienzo: el panel menos el historial, el encabezado, el pie, los márgenes y los bordes
    const availW = Math.max(400, this.width - DRAWER - 2 * 14 - 12 - 4);
    const availH = Math.max(300, this.height - 2 * 14 - 22 - 24 - 2 * 10 - 2);
    const { w, level } = fit(layout(nodes).leaves, availW, availH);
    this.geo = layout(nodes, w, level, availW);
    const es = edges(nodes, this.geo.pos, this.geo.kids);
    const s = this.data?.slots ?? [0, 3];
    const sub = this.data?.demo ? "EJEMPLO · d vuelve a lo real" : `${s[0]}/${s[1]} slots${this.data?.queued ? ` · cola ${this.data.queued}` : ""}`;
    const heads = LEVELS.map((name, c) => div().absolute().left(PAD).top(TOP + c * level - 17)
      .text_size(9.5).font_semibold().text_color(t.dim).child(name.toUpperCase()));
    const empty = nodes.length <= 2 && !this.data?.demo;
    const canvas = div().id("apv-tree").relative().flex_none().w(this.geo.width).h(Math.max(this.geo.height, availH))
      .children([...heads, ...this.lines(t, es), ...nodes.map((n) => this.box(t, n, this.geo.pos[n.id]))])
      .when(empty, (el) => el.child(div().absolute().left(PAD).top(TOP + 2 * level - 17).w(520).text_size(12).text_color(t.dim)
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
