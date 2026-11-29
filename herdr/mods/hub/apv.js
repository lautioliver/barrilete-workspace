// alt+v: el Agent Progress View. A la izquierda, el árbol de las sesiones con lease del supervisor (ADR-003), de
// arriba hacia abajo: vos, supervisor, plan, implementadores y revisión; cada caja dice su modelo y qué está haciendo.
// A la derecha, «Te espera»: lo que una sesión te pide (una pregunta con sus opciones, un permiso, un plan por
// aprobar, un lease sin latido), primero lo que más tiempo lleva. Una pregunta se contesta con 1-9 (bk _apv --key
// vuelve a leer la pantalla del agente y aprieta esa tecla); lo que pide escribir, un permiso o un plan, en su
// terminal o en la tuya. Sin nada esperando, la derecha es el detalle de la caja elegida. Los datos son los de
// `bk _apv` (lib/herdr_apv.py); la pregunta se lee de la pantalla en el momento y no se guarda. «d» cambia a la
// escena de ejemplo. Herdr no dibuja curvas: las líneas son divs rectos puestos con posición absoluta.

import { View, div } from "gpui-kit";
import { v_flex, h_flex } from "gpui-base";
import { theme, props, closeOverlay, terminals, settings } from "herdr";
import { bk, chips, reveal } from "./kit.js";

const EVERY = 5000;                        // cada cuánto relee
const NODE_H = 50, PAD = 18, TOP = 18;
const W_MIN = 160, W_MAX = 250, HGAP = 16; // ancho de las cajas: el que entre, entre esos dos
const LEVEL = 82, LEVEL_MAX = 120;         // alto de cada nivel: crece hasta llenar el lienzo
const SIDE = 380;                          // la columna de la derecha
const LEVELS = 5;                          // vos, supervisor, plan, implementadores, revisión
// El color de la etiqueta del modelo, por proveedor (los de lib/supervisor.py PROVIDERS); otro, gris
const PROVIDER = { claude: "ansi11", codex: "ansi2", agy: "ansi4" };

export function providerColor(t, provider) {
  return t[PROVIDER[provider]] ?? t.dim;
}

// El CI del PR de una tarea (lib/herdr_apv.py pr_status): marca y color. Sin checks, solo el número del PR
const CI = { ok: ["✓", "ansi2"], fail: ["✗", "ansi1"], pending: ["●", "ansi3"] };

export function ciLabel(n) {
  if (!n?.pr) return null;
  const [mark] = CI[n.pr.ci] ?? [""];
  const own = n.title === `PR #${n.pr.n}`;          // un revisor ya se llama como su PR: solo el CI
  return [own ? (mark ? `CI ${mark}` : "") : `PR #${n.pr.n}${mark ? " " + mark : ""}`, n.pr.ci];
}

// El ancho de las cajas y el alto de los niveles para que `leaves` hojas y los 5 niveles llenen el lienzo
export function fit(leaves, availW, availH) {
  const n = Math.max(leaves, 1);
  const w = Math.max(W_MIN, Math.min(W_MAX, Math.floor((availW - 2 * PAD - (n - 1) * HGAP) / n)));
  const level = Math.max(LEVEL, Math.min(LEVEL_MAX, Math.floor((availH - TOP - PAD - NODE_H) / (LEVELS - 1))));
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
  return { pos, kids, width: Math.max(availW, treeW + 2 * PAD), height: TOP + (LEVELS - 1) * level + NODE_H + PAD, leaves: cols };
}

// Los tramos de cada familia: del padre hacia abajo hasta la barra, la barra y de la barra a cada hijo. kind "v" es
// vertical y "h" horizontal; x, y es donde empieza y len cuánto mide. El tramo al hijo lleva el tono de su línea.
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
      out.push({ kind: "v", x: K.x + K.w / 2, y: bus, len: K.y - bus, tone: k.edge?.tone ?? "", child: k.id });
    }
  }
  return out;
}

// Cuánto hace, corto: «9 min», «2 h»
export function since(epoch, now = Date.now() / 1000) {
  if (!epoch) return "";
  const m = Math.floor((now - epoch) / 60);
  return m < 1 ? "recién" : m < 60 ? `${m} min` : `${Math.floor(m / 60)} h`;
}

// Las opciones que se eligen con una tecla: las de una pregunta de una sola respuesta que no piden escribir
export function pickable(ask) {
  if (ask?.kind !== "question" || ask.multi) return [];
  return (ask.options ?? []).filter((o) => !o.free && o.n >= 1 && o.n <= 9);
}

export default class Apv extends View {
  init(_p, cx) {
    this.data = null;
    this.error = null;
    this.msg = null;          // lo último que pasó al apretar una tecla: { text, tone }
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
      if (!ids.includes(this.sel)) this.sel = this.waiting()[0] ?? ids[0] ?? null;
      cx.notify();
    });
  }

  waiting() { return (this.data?.waiting ?? []).filter((id) => this.node(id)); }

  close() {
    if (this.closed) return;
    this.closed = true;
    closeOverlay(props().overlay);
  }

  node(id) { return (this.data?.nodes ?? []).find((n) => n.id === id) ?? null; }

  // Flechas: ↑ al padre, ↓ al primer hijo, ←/→ al de al lado en el mismo nivel; tab, a lo siguiente que te espera
  move(k) {
    const ns = this.data?.nodes ?? [], cur = this.node(this.sel);
    if (k === "tab") {
      const w = this.waiting();
      if (w.length) this.sel = w[(w.indexOf(this.sel) + 1) % w.length];
      return;
    }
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

  // 1-9 sobre una pregunta: bk _apv --key relee la pantalla del agente y aprieta la tecla. En el ejemplo no manda nada.
  answer(n, digit, cx) {
    const opt = pickable(n?.ask).find((o) => o.n === digit);
    if (!opt) return false;
    if (this.data?.demo) { this.msg = { text: `ejemplo: elegirías «${opt.label}»`, tone: "dim" }; return true; }
    this.msg = { text: `mandando «${opt.label}» a ${n.title}…`, tone: "dim" };
    cx.spawn(async (cx) => {
      try {
        const r = await bk(["_apv", "--key", n.pane, String(digit)], { json: true, timeout: 10000 });
        this.msg = r.ok ? { text: `${n.title}: elegiste «${r.chose}»`, tone: "done" } : { text: r.error, tone: "ask" };
      } catch (e) { this.msg = { text: String(e?.message ?? e), tone: "ask" }; }
      cx.notify();
      cx.timer.after(900, (cx) => this.load(cx));   // la pregunta siguiente, o que ya no espera
    });
    return true;
  }

  reconcile(cx) {
    if (this.data?.demo) { this.msg = { text: "ejemplo: correría bk supervisor reconcile", tone: "dim" }; return; }
    this.msg = { text: "bk supervisor reconcile…", tone: "dim" };
    cx.spawn(async (cx) => {
      try {
        const r = await bk(["_apv", "--reconcile"], { json: true, timeout: 20000 });
        this.msg = r.ok ? { text: r.text, tone: "done" } : { text: r.error, tone: "ask" };
      } catch (e) { this.msg = { text: String(e?.message ?? e), tone: "ask" }; }
      this.load(cx);
    });
  }

  onKey(e, cx) {
    const k = e.key, m = e.modifiers, cur = this.node(this.sel);
    if (k === "escape") return this.close();
    if (["left", "right", "up", "down", "tab"].includes(k)) this.move(k);
    else if (/^[1-9]$/.test(k) && !m.control && this.answer(cur, Number(k), cx)) { /* contestó */ }
    else if (k === "r" && !m.control && cur?.state === "stale") this.reconcile(cx);
    else if (k === "d" && !m.control) { this.demo = !this.demo; this.sel = null; this.msg = null; this.load(cx); }
    else if (m.control && k === "r") this.load(cx);
    else if (k === "enter") { const term = this.terminalOf(cur); if (term) { this.close(); reveal(term); return; } }
    else return;
    cx.stop_propagation();
    cx.notify();
  }

  color(t, s) {
    return { working: t.working, ask: t.blocked, stale: t.ansi3, done: t.done, idle: t.idle, human: t.ansi6 }[s] ?? t.dim;
  }

  tags(t, models, size = 10) {
    return (models ?? []).map((m) => div().flex_none().px(5).rounded(4).bg(providerColor(t, m.provider))
      .text_size(size).font_semibold().text_color(t.background).child(m.text));
  }

  ci(t, n, size = 10.5) {
    const l = ciLabel(n);
    if (!l || !l[0]) return [];
    return [div().flex_none().text_size(size).font_semibold().text_color(t[CI[l[1]]?.[1]] ?? t.dim).child(l[0])];
  }

  dot(t, state, size = 7) {
    return div().size(size).flex_none().rounded_full().bg(this.color(t, state))
      .when(state === "working", (el) => el.loop("opacity", { from: 1, to: 0.3, period: 1600 }));
  }

  box(t, n, P) {
    const on = n.id === this.sel, wants = n.state === "ask" || n.state === "stale";
    const quiet = n.state === "done" || (n.state === "idle" && n.col > 2);
    return v_flex().id(`apv-${n.id}`).absolute().left(P.x).top(P.y).w(P.w).h(NODE_H).px(10).justify_center().gap(4)
      .rounded(8).border_1().bg(quiet ? t.background : t.surface ?? t.background)
      .border_color(on ? t.foreground : n.state === "ask" ? t.blocked : n.state === "stale" ? t.ansi3 : t.border)
      .when(n.state === "stale" && !on, (el) => el.border_dashed())
      .cursor_pointer().hover((s) => s.border_color(on ? t.foreground : t.muted))
      .on_click((_e, cx) => { if (this.sel === n.id) { const term = this.terminalOf(n); if (term) { this.close(); reveal(term); return; } } this.sel = n.id; cx.notify(); })
      .child(h_flex().gap(6).items_center()
        .child(this.dot(t, n.state))
        .child(div().flex_none().text_size(12.5).font_semibold().text_color(quiet ? t.muted : t.foreground).child(n.title))
        .children(this.ci(t, n))
        .child(div().flex_1())
        .child(h_flex().min_w(0).gap(4).overflow_hidden().children(this.tags(t, n.models))))
      .child(div().truncate().text_size(11).text_color(wants ? this.color(t, n.state) : t.dim).child(n.line ?? ""));
  }

  lines(t, es) {
    const out = [];
    es.forEach((s, i) => {
      const c = s.tone === "hot" ? t.accent : s.tone === "ask" ? t.blocked : s.tone === "warn" ? t.ansi3 : t.border;
      out.push(div().id(`apv-l${i}`).absolute().left(s.kind === "h" ? s.x : s.x - 0.5).top(s.kind === "h" ? s.y - 0.5 : s.y)
        .w(s.kind === "h" ? s.len : 1).h(s.kind === "h" ? 1 : s.len).bg(c));
      if (s.tone === "hot" && s.len > 18) {   // un pulso que baja por el tramo de lo que acaba de pasar
        out.push(div().absolute().left(s.x - 2.5).size(5).rounded_full().bg(c).loop("top", { from: s.y, to: s.y + s.len - 5, period: 1800 }));
      }
    });
    return out;
  }

  // Una opción de la pregunta: su número (la tecla), el texto y, abajo, la descripción
  option(t, o, keyed) {
    return h_flex().gap(10).items_start().py(5)
      .child(div().flex_none().w(20).h(20).rounded(5).border_1().border_color(keyed ? t.blocked : t.border)
        .text_size(11).font_semibold().text_color(keyed ? t.blocked : t.dim).flex().items_center().justify_center().child(String(o.n)))
      .child(v_flex().min_w(0).gap(1)
        .child(div().text_size(12.5).text_color(keyed ? t.foreground : t.dim).child(o.free ? `${o.label} · en su terminal` : o.label))
        .when(Boolean(o.desc), (el) => el.child(div().text_size(11).text_color(t.dim).child(o.desc))));
  }

  // Lo que pide el nodo, en grande: la pregunta y sus opciones, el permiso, el plan o el lease sin latido
  ask(t, n) {
    const a = n.ask, term = this.terminalOf(n), keys = pickable(a);
    const head = h_flex().gap(8).items_center()
      .child(this.dot(t, n.state, 8))
      .child(div().text_size(14).font_bold().text_color(t.foreground).child(n.title))
      .children(this.ci(t, n, 11.5))
      .children(this.tags(t, n.models, 10.5))
      .child(div().flex_1())
      .child(div().text_size(11).text_color(t.dim).child(n.since ? `hace ${since(n.since)}` : ""));
    const body = v_flex().gap(6);
    if (a?.kind === "question") {
      if (a.tabs?.length > 1) body.child(div().text_size(10.5).text_color(t.dim).child(a.tabs.join("  ·  ")));
      body.child(div().text_size(13.5).text_color(t.foreground).child(a.question || "Te pregunta algo que no se pudo leer de su pantalla."));
      body.child(v_flex().pt(2).children((a.options ?? []).map((o) => this.option(t, o, keys.includes(o)))));
      if (a.multi) body.child(div().text_size(11).text_color(t.dim).child("Elige varias: se contesta en su terminal."));
    } else if (a?.kind === "permission") {
      body.child(div().text_size(12.5).text_color(t.muted).child(a.prompt || "Pide permiso"));
      if (a.text) body.child(div().p(8).rounded(6).bg(t.surface ?? t.background).text_size(11.5).text_color(t.foreground).child(a.text));
      body.child(div().text_size(11).text_color(t.dim).child("Los permisos se aprueban en su terminal."));
    } else if (n.state === "stale") {
      body.child(div().text_size(12.5).text_color(t.ansi3).child(n.line ?? "sin latido"));
      body.child(div().text_size(11.5).text_color(t.muted).child("Retiene el issue y el slot hasta que el supervisor lo reconcilie."));
    } else {
      body.child(div().text_size(12.5).text_color(t.blocked).child(n.line ?? ""));
      if (n.role === "plan del supervisor") body.child(div().text_size(11.5).text_color(t.muted).child(`bk approve ${n.meta?.[0] ?? ""}, desde tu terminal`));
    }
    const hint = [keys.length ? `1-${keys[keys.length - 1].n} elegir` : "", n.state === "stale" ? "r reconciliar" : "",
                  term ? "enter ir a su terminal" : ""].filter(Boolean).join("  ·  ");
    return v_flex().gap(10).p(14).rounded(10).border_1().border_color(n.state === "stale" ? t.ansi3 : t.blocked)
      .bg(t.background).child(head).child(body)
      .when(Boolean(hint), (el) => el.child(div().text_size(10.5).text_color(t.dim).child(hint)));
  }

  // Una fila de lo demás que espera: elegirla la abre arriba
  row(t, n) {
    return h_flex().id(`apv-w-${n.id}`).gap(8).items_center().px(10).py(7).rounded(7).cursor_pointer()
      .hover((s) => s.bg(t.hover ?? t.surface)).on_click((_e, cx) => { this.sel = n.id; cx.notify(); })
      .child(this.dot(t, n.state))
      .child(div().text_size(12).font_semibold().text_color(t.foreground).child(n.title))
      .child(div().min_w(0).flex_1().truncate().text_size(11.5).text_color(this.color(t, n.state)).child(n.line ?? ""))
      .child(div().flex_none().text_size(10.5).text_color(t.dim).child(n.since ? since(n.since) : ""));
  }

  // El detalle de una caja que no espera nada: rol, modelo, datos y lo último que pasó
  detail(t, n) {
    const term = this.terminalOf(n);
    return v_flex().gap(8).p(14)
      .child(div().text_size(10).font_semibold().text_color(t.dim).child((n.role ?? "").toUpperCase()))
      .child(h_flex().gap(8).items_center().child(this.dot(t, n.state, 8))
        .child(div().text_size(15).font_bold().text_color(t.foreground).child(n.title)).children(this.ci(t, n, 12))
        .children(this.tags(t, n.models, 10.5)))
      .child(div().text_size(12).text_color(t.muted).child(n.line ?? ""))
      .child(v_flex().gap(2).children((n.meta ?? []).slice(1).map((m) => div().truncate().text_size(11).text_color(t.dim).child(m))))
      .when(Boolean(term), (el) => el.child(div().text_size(11).text_color(t.accent).child("enter: ir a su terminal")))
      .child(v_flex().pt(6).gap(6).children((n.history ?? []).slice(0, 5).map((h) => h_flex().gap(10).items_start()
        .child(div().flex_none().w(38).text_size(10.5).text_color(t.dim).child(h.at))
        .child(div().min_w(0).text_size(11.5).text_color(h.tone === "ask" ? t.blocked : h.tone === "warn" ? t.ansi3 : t.muted).child(h.text)))));
  }

  side(t) {
    const w = this.waiting(), cur = this.node(this.sel);
    const open = cur && w.includes(cur.id) ? cur : w.length ? this.node(w[0]) : null;
    const rest = w.filter((id) => id !== open?.id).map((id) => this.node(id));
    const title = (text, n) => h_flex().gap(8).items_center().px(4)
      .child(div().text_size(10.5).font_semibold().text_color(t.dim).child(text))
      .when(n > 0, (el) => el.child(div().px(6).rounded(8).bg(t.blocked).text_size(10).font_bold().text_color(t.background).child(String(n))));
    const col = v_flex().size_full().gap(10).min_w(0);
    if (w.length) {
      col.child(title("TE ESPERA", w.length)).child(this.ask(t, open));
      if (rest.length) col.child(v_flex().gap(2).children(rest.map((n) => this.row(t, n))));
    } else {
      col.child(title("TE ESPERA", 0)).child(div().px(4).text_size(12.5).text_color(t.dim).child("Nada. Cuando un agente te pregunte, la pregunta y sus opciones aparecen acá."));
    }
    if (cur && !w.includes(cur.id)) col.child(div().h(1).bg(t.border)).child(this.detail(t, cur));
    return col;
  }

  render() {
    const t = theme();
    const nodes = this.data?.nodes ?? [];
    const availW = Math.max(400, this.width - SIDE - 2 * 16 - 14 - 2);
    const availH = Math.max(300, this.height - 2 * 16 - 26 - 24 - 2 * 12 - 2);
    const { w, level } = fit(layout(nodes).leaves, availW, availH);
    this.geo = layout(nodes, w, level, availW);
    const es = edges(nodes, this.geo.pos, this.geo.kids);
    const s = this.data?.slots ?? [0, 3];
    const sub = this.data?.demo ? "ejemplo · d vuelve a lo real" : `${s[0]}/${s[1]} slots${this.data?.queued ? ` · cola ${this.data.queued}` : ""}`;
    const empty = nodes.length <= 2 && !this.data?.demo;
    const canvas = div().id("apv-tree").relative().flex_none().w(this.geo.width).h(Math.max(this.geo.height, availH))
      .children([...this.lines(t, es), ...nodes.map((n) => this.box(t, n, this.geo.pos[n.id]))])
      .when(empty, (el) => el.child(div().absolute().left(PAD).top(TOP + 2 * level).w(460).text_size(12).text_color(t.dim)
        .child("El supervisor no tiene planes con lease. Cuando bk run reserve con el supervisor, cada sesión aparece acá. «d» muestra un ejemplo.")));
    const cur = this.node(this.sel);
    const foot = h_flex().flex_none().h(24).gap(14).items_center().text_size(11).text_color(t.dim)
      .children([["←↑↓→", "moverse"], ["tab", "lo que sigue"], ...(pickable(cur?.ask).length ? [["1–9", "elegir"]] : []),
                 ...(cur?.state === "stale" ? [["r", "reconciliar"]] : []), ["enter", "ir a la terminal"],
                 ["d", this.data?.demo ? "datos reales" : "ejemplo"], ["esc", "cerrar"]]
        .map(([k, w]) => h_flex().gap(6).items_center().child(chips(t, k)).child(w)))
      .child(div().flex_1())
      .when(Boolean(this.msg), (el) => el.child(div().max_w(460).truncate().text_size(11.5)
        .text_color(this.msg.tone === "ask" ? t.blocked : this.msg.tone === "done" ? t.done : t.muted).child(this.msg.text)));
    return v_flex().id("bk-apv").track_focus(this.handle).size_full().p(16).gap(12).bg(t.popover)
      .on_key_down((e, cx) => this.onKey(e, cx))
      .on_size_change((size, cx) => {
        const w = Math.floor(size.width / (settings().zoom ?? 1));
        const h = Math.floor(size.height / (settings().zoom ?? 1));
        if (Math.abs(w - this.width) > 4 || Math.abs(h - this.height) > 4) { this.width = w; this.height = h; cx.notify(); }
      })
      .child(h_flex().flex_none().h(26).gap(10).items_center()
        .child(div().text_size(14).font_semibold().text_color(t.foreground).child("Agentes en vivo"))
        .child(div().text_size(12).text_color(this.data?.demo ? t.ansi3 : t.dim).child(sub))
        .child(div().flex_1())
        .when(Boolean(this.error), (el) => el.child(div().max_w(420).truncate().text_size(11.5).text_color(t.blocked).child(this.error ?? ""))))
      .child(h_flex().flex_1().min_h(0).gap(14).items_stretch()
        .child(div().id("apv-scroll").flex_1().min_w(0).overflow_hidden().rounded(12).border_1().border_color(t.border).bg(t.background)
          .child(this.data ? canvas : div().p(16).text_size(13).text_color(t.dim).child(this.error ?? "Leyendo…")))
        .child(div().id("apv-side").w(SIDE).flex_none().overflow_hidden().child(this.side(t))))
      .child(foot);
  }
}
