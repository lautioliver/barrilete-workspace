// Cerrar un chat que siguió de otros por handoffs (instalado como mods/bk-cerrar): la cadena entera de «antes»
// (etiqueta bk.from del nuevo, lib/herdr.sh; la misma que arma lineage() en la barra de agentes) en una lista, con
// título, cuándo y estado, y todos marcados. Enter cierra los marcados, «Cerrar todos (N)» cierra todos, espacio (o un
// clic) desmarca el que querés guardar. Lo abren el «Cerrar…» del clic derecho (herdr/mods/menu) y ctrl+x de
// Sesiones (herdr/mods/hub/sessions.js), solo si el chat tiene un «antes» vivo; sin «antes» cierran como siempre.
// props: { terminal } (el chat que se cierra).
//
// Con props { many: true } («Cerrar varios chats y terminales…» de alt+k, ctrl+shift+x de Sesiones y de Agentes) lista
// todos los chats y terminales abiertos (closable()), sin nada marcado: espacio o clic marca los que cerrás, «a» marca o
// desmarca todos y Enter cierra los marcados. Arriba van los quietos y los listos más viejos, lo que suele sobrar.

import { View, div, svg } from "gpui-kit";
import { v_flex, h_flex } from "gpui-base";
import { agents, terminals, panes, spaces, run, exec, props, closeOverlay, theme, notify, shared, settings } from "herdr";
import { ICONS, PROSE, WORD, ago, ids, said, mark, keycap } from "./kit.js";

// El tamaño con el que lo abren el menú y Sesiones (el mismo que mod.json; un test los compara)
export const SIZE = { kind: "dialog", width: 540, height: 400 };
const bin = () => shared("bk.bin") || "bk";
// Cada fila mide 44 y van separadas por 2. La lista corre el scroll a mano, como Panel (hub/kit.js): con
// overflow_y_scroll, ↑↓ movía la elegida fuera de la vista y la lista no la seguía.
const ROW = 44, STEP = ROW + 2;
const pinned = (x) => Boolean(x?.pinned || x?.labels?.["herdr.pinned"]);

// La cadena de un chat: [él, el chat del que siguió, el de antes de ese…], solo terminales vivas. Como lineage():
// un viejo fijado conserva su fila (corta la cadena) y una vuelta se corta.
export function chain(address, all = terminals()) {
  const live = new Map(all.filter((x) => x.state === "live").map((x) => [x.address, x]));
  if (!live.has(address)) return [];
  const out = [address];
  for (let cur = live.get(address); cur;) {
    const from = cur.labels?.["bk.from"];
    const old = from && !out.includes(from) ? live.get(from) : null;
    if (!old || pinned(old)) break;
    out.push(from);
    cur = old;
  }
  return out;
}

// Lo que entra en «Cerrar varios…»: chats y terminales vivas en una pestaña. Sin los agentes del kit (se cierran con
// bk stop desde Agentes, alt+a, porque cancelan su tarea), el ayudante (bk.kind=ayuda, alt+y), los sub-agentes (son de
// su padre), los fijados ni lo que no está en un pane (bloques del layout, popups). Orden: quietos y terminales sin
// agente primero, después listos, los que te esperan y los que trabajan; dentro de cada uno, el más viejo arriba.
const ORDER = { idle: 0, done: 1, blocked: 2, working: 3 };
export function closable(all = terminals(), live = agents(), inPanes = panes()) {
  const status = new Map(live.map((g) => [g.address, g.status]));
  const shown = new Set(inPanes.map((p) => p.terminal));
  return all.filter((x) => x.state === "live" && shown.has(x.address) && !x.parent && !pinned(x)
      && !["agent", "ayuda"].includes(x.labels?.["bk.kind"]))
    .map((x, i) => ({ x, i, o: ORDER[status.get(x.address)] ?? 0 }))
    .sort((p, q) => p.o - q.o || (p.x.status_ms ?? Infinity) - (q.x.status_ms ?? Infinity) || p.i - q.i)
    .map(({ x }) => x.address);
}

// Cerrar una terminal como ctrl+x de Sesiones: un agente del kit con bk stop; si no, su pestaña si es lo único que
// tiene, si no solo su pane, y sin pane su terminal. Este popup ya es la confirmación.
export function shut(address) {
  const x = terminals().find((t) => t.address === address);
  const L = x?.labels ?? {};
  if (L["bk.kind"] === "agent" && L["bk.win"]) return exec(bin(), ["stop", L["bk.win"]], { timeout: 30000 });
  const all = panes();
  const pane = all.find((p) => p.terminal === address);
  if (pane && all.filter((p) => p.tab === pane.tab).length === 1) run("tab.close", { id: pane.tab, confirmed: true });
  else if (pane) run("pane.close", { pane: pane.pane });
  else run("terminal.kill", { terminal: address });
}

export default class Cerrar extends View {
  init(_props, cx) {
    this.handle = cx.focus_handle();
    this.handle.focus();
    this.at = 0;
    this.many = Boolean(props()?.many);
    this.list = this.many ? closable() : chain(props()?.terminal);
    this.off = new Set();     // cadena: los que desmarcaste (los demás se cierran)
    this.on = new Set();      // varios: los que marcaste (solo esos se cierran)
    this.info = new Map();    // terminal → { title, age_min } de bk _hub sessions
    cx.spawn(async (cx) => {
      try {
        const r = await exec(bin(), ["_hub", "sessions"], { timeout: 20000 });
        if (r.code === 0) for (const s of JSON.parse(r.stdout).open ?? []) if (s.terminal) this.info.set(s.terminal, s);
      } catch (_) { /* sin bk: sin cuándo, y el título de Herdr */ }
      cx.notify();
    });
  }

  marked() { return this.list.filter((a) => (this.many ? this.on.has(a) : !this.off.has(a))); }

  toggle(a) { const s = this.many ? this.on : this.off; s.has(a) ? s.delete(a) : s.add(a); }

  // «a» en «varios» (sin buscador, la letra sola no escribe en ningún lado): todos marcados, o ninguno si ya estaban todos
  toggleAll() { this.on = this.on.size === this.list.length ? new Set() : new Set(this.list); }

  isChat(a) { return terminals().find((t) => t.address === a)?.labels?.["bk.kind"] === "chat"; }

  // Debajo del título: «chat · Espacio · te espera · 2 h» (varios) o «antes · te espera · 2 h» (cadena)
  metaOf(a, i, status) {
    const x = terminals().find((t) => t.address === a);
    const min = this.info.get(a)?.age_min;
    const when = min != null ? ago(min * 60000) : this.many && x?.status_ms ? ago(Date.now() - x.status_ms) : "";
    const word = status ? WORD[status] ?? status : "";
    if (!this.many) return [i === 0 ? "este chat" : "antes", word, min == null ? "" : ago(min * 60000)].filter(Boolean).join(" · ");
    const space = spaces().find((s) => s.id === x?.labels?.["herdr.space"])?.name ?? "";
    return [this.isChat(a) || status ? "chat" : "terminal", space, word, when].filter(Boolean).join(" · ");
  }

  // El título que muestra la barra: el nombre del chat (bk.name o el de su pestaña), el de bk, el del agente
  titleOf(a) {
    const x = terminals().find((t) => t.address === a);
    const L = x?.labels ?? {};
    const tab = spaces().flatMap((s) => s.tabs ?? []).find((tb) => tb.id === L["herdr.tab"]);
    const ag = agents().find((g) => g.address === a);
    return L["bk.name"] || (tab?.named ? tab.name : "") || L["bk.autotitle"] || this.info.get(a)?.title
      || said(ag?.title, ag?.program, a) || x?.name || a;
  }

  done(which) {
    if (!which.length) return;
    const one = which.length === 1 ? this.titleOf(which[0]) : "";
    for (const a of which) shut(a);
    closeOverlay(props().overlay);
    const kept = this.list.length - which.length;
    if (this.many) return notify({ title: one ? `Cerré «${one}»` : `Cerré ${which.length} chats y terminales`,
      body: kept ? `quedan abiertos ${kept}` : "", level: "info", timeout: 3000 });
    notify({ title: one ? `Cerré «${one}»` : `Cerré ${which.length} chats`,
      body: kept ? `quedan abiertos ${kept} de la cadena` : "", level: "info", timeout: 3000 });
  }

  render() {
    const t = theme();
    const list = this.list;
    const n = ids();
    const shown = this.marked();
    const picked = new Set(shown);
    this.at = Math.max(0, Math.min(this.at, list.length - 1));
    // Lo que entra en la lista (listH, medido) y el scroll justo para que la elegida se vea
    const H = this.listH ?? 0, total = list.length * STEP - 2;
    const fixed = H > 0 && total > H, max = Math.max(0, total - H);
    this.scroll = this.scroll ?? 0;
    if (fixed) {
      const top = this.at * STEP;
      if (top < this.scroll) this.scroll = top;
      if (top + ROW > this.scroll + H) this.scroll = top + ROW - H;
    }
    this.scroll = fixed ? Math.max(0, Math.min(this.scroll, max)) : 0;
    const button = (id, label, on, primary, click) => div().id(id).h(28).px(12).flex().items_center().rounded(7)
      .text_size(12.5).when(on, (el) => el.cursor_pointer().on_click(click))
      .bg(primary && on ? t.ansi1 ?? t.blocked : t.raised).border_1().border_color(primary && on ? t.ansi1 ?? t.blocked : t.border)
      .text_color(!on ? t.dim : primary ? t.accent_foreground ?? t.background : t.foreground)
      .hover((s) => (on ? s.bg(primary ? t.ansi1 ?? t.blocked : t.hover) : s))
      .child(label);
    const row = (a, i) => {
      const on = i === this.at, keep = !picked.has(a);
      const status = agents().find((g) => g.address === a)?.status;
      const meta = this.metaOf(a, i, status);
      return h_flex().id(`cc-${a}`).h(ROW).px(10).gap(10).flex_none().rounded(7).items_center().cursor_pointer()
        .when(on, (el) => el.bg(t.selected))
        .hover((s) => s.bg(on ? t.selected : t.hover))
        .on_hover((h, cx) => { if (h && this.at !== i) { this.at = i; cx.notify(); } })
        .on_click((_e, cx) => { this.at = i; this.toggle(a); cx.notify(); })
        .child(div().size(16).flex_none().flex().items_center().justify_center().rounded(4).border_1()
          .border_color(keep ? t.border : t.ansi1 ?? t.blocked).when(!keep, (el) => el.bg(t.ansi1 ?? t.blocked))
          .when(!keep, (el) => el.child(svg(ICONS + "check.svg").size(12).text_color(t.accent_foreground ?? t.background))))
        .child(keycap(t, n.get(a), { size: 20 }))
        .child(v_flex().flex_1().min_w(0).gap(2)
          .child(div().truncate().font_family(PROSE).text_size(13).text_color(keep ? t.muted : t.foreground).child(this.titleOf(a)))
          .child(div().truncate().text_size(11).text_color(t.dim).child(keep && !this.many ? `${meta} · queda abierto` : meta)))
        .when(Boolean(status), (el) => el.child(mark(t, status)));
    };
    return v_flex().id("bk-cerrar").track_focus(this.handle).size_full().min_h(0).p(14).gap(10).bg(t.popover)
      .on_key_down((e, cx) => {
        const a = list[this.at];
        if (e.key === "escape") return closeOverlay(props().overlay);
        if (!list.length) return;
        if (e.key === "down") this.at = (this.at + 1) % list.length;
        else if (e.key === "up") this.at = (this.at + list.length - 1) % list.length;
        else if (e.key === "space" && a) this.toggle(a);
        else if (this.many && (e.key === "a" || e.key === "A")) this.toggleAll();
        // En «varios», ctrl+enter no cierra todo: también lo que dejaste sin marcar (este chat, por ejemplo)
        else if (e.key === "enter") return this.done(e.modifiers?.control && !this.many ? list : this.marked());
        else return;
        cx.notify();
      })
      .child(v_flex().gap(3).flex_none()
        .child(div().font_family(PROSE).text_size(15).font_medium().text_color(t.foreground)
          .child(this.many ? "Cerrar chats y terminales"
            : list.length > 1 ? `Cerrar este chat y ${list.length === 2 ? "el de antes" : `sus ${list.length - 1} de antes`}` : "Cerrar este chat"))
        .child(div().text_size(11.5).text_color(t.dim)
          .child(this.many ? "Marcá (espacio o clic) los que querés cerrar; la conversación de un chat queda en Sesiones para retomarla. Los agentes del kit se cierran desde Agentes (alt+a)."
            : "Siguieron uno de otro por handoffs. Se cierran los marcados: desmarcá (espacio o clic) los que querés guardar.")))
      .child(v_flex().id("cc-list").flex_1().min_h(0).relative().overflow_hidden().when(!fixed, (el) => el.gap(2))
        .on_size_change((size, cx) => {
          const h = Math.floor(size.height / (settings()?.zoom ?? 1));
          if (h > 0 && h !== this.listH) { this.listH = h; cx.notify(); }
        })
        .on_scroll_wheel((e, cx) => {
          if (!fixed) return;
          this.scroll = Math.max(0, Math.min(this.scroll - e.delta.y, max));
          // La elegida no queda fuera de la vista: si no, el próximo render volvería el scroll a ella
          while (this.at < list.length - 1 && this.at * STEP < this.scroll) this.at++;
          while (this.at > 0 && this.at * STEP + ROW > this.scroll + H) this.at--;
          cx.notify();
        })
        .children(list.map((a, i) => [a, i]).filter(([, i]) => !fixed || (i * STEP + ROW > this.scroll && i * STEP < this.scroll + H))
          .map(([a, i]) => (fixed ? row(a, i).absolute().left(0).right(0).top(i * STEP - this.scroll) : row(a, i))))
        .when(!list.length, (el) => el.child(div().p(20).text_size(12.5).text_color(t.dim).child("No hay chats ni terminales abiertos."))))
      .child(h_flex().flex_none().gap(8).items_center().justify_end()
        .child(div().flex_1().text_size(11).text_color(t.dim).child(this.many ? "↑↓ mover · espacio marcar · a todos · esc cancelar" : "↑↓ mover · espacio marcar · esc cancelar"))
        .when(this.many, (el) => el.child(button("cc-all", shown.length === list.length && list.length ? "Desmarcar todos" : `Marcar todos (${list.length})`, list.length > 0, false, (_e, cx) => { this.toggleAll(); cx?.notify(); })))
        .when(!this.many, (el) => el.child(button("cc-all", `Cerrar todos (${list.length})`, list.length > 0, false, () => this.done(list))))
        .child(button("cc-go", `Cerrar ${shown.length === list.length ? "" : "marcados "}(${shown.length}) ↵`, shown.length > 0, true, () => this.done(this.marked()))));
  }
}
