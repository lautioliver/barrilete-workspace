// alt+u: la pestaña Insights. Arriba el rango y la cobertura, después los KPIs (tokens, costo y rondas por PR mergeado,
// y los totales), la serie diaria y tres listas con el teclado: modelos, roles (con lo no atribuido) y las sesiones de
// mayor consumo. Los datos son de `bk _hub insights`, que llama a `bk insights --json`: acá no se leen transcripts ni se
// calcula ningún costo. El costo es ≈ API (equivalente por API): con suscripción es una referencia, no una factura.
// Teclas: tab / shift-tab cambian de lista · ↑↓ j k inicio fin página mueven la fila · f cambia el rango · ctrl-r ingiere y
// vuelve a contar · esc o q cierran. Colores: los del tema de Herdr (que sale de lib/gentle.py).

import { View, div } from "gpui-kit";
import { v_flex, h_flex } from "gpui-base";
import { theme, props, closeOverlay } from "herdr";
import { bk, chips, plural } from "./kit.js";

const MES = ["ene", "feb", "mar", "abr", "may", "jun", "jul", "ago", "sep", "oct", "nov", "dic"];
const ROW = 28, ROWS = 6;   // alto de una fila de las listas y cuántas se ven a la vez
const PAGE = 5;             // cuánto salta la página
const SECTIONS = [["models", "Por modelo"], ["roles", "Por rol"], ["sessions", "Sesiones de mayor consumo"]];
const RANGES = [{ label: "todo" }, { label: "últimos 30 días", days: 30 }, { label: "últimos 7 días", days: 7 }];
const NO_DATA = "Sin datos todavía: bk insights ingest los trae de los transcripts.";

// 340000 → 340k · 1234567 → 1.2M · 12734710739 → 12.7B
function human(n) {
  n = Math.round(Number(n) || 0);
  for (const [lim, unit] of [[1e9, "B"], [1e6, "M"], [1e3, "k"]]) {
    if (n < lim * 0.9995) continue;
    const v = n / lim;
    return (v >= 99.95 ? String(Math.round(v)) : v.toFixed(1).replace(/\.0$/, "")) + unit;
  }
  return String(n);
}

// 126.7 → $126.70 · 5321.28 → $5,321 (los grandes, sin centavos) · null → N/D (sin tarifa: nunca $0.00)
function money(x, cents = true) {
  if (x == null) return "N/D";
  x = Math.round((Number(x) || 0) * 100) / 100;
  const whole = !cents || x >= 1000;
  const [int, dec] = (whole ? String(Math.round(x)) : x.toFixed(2)).split(".");
  return "$" + int.replace(/\B(?=(\d{3})+$)/g, ",") + (dec ? "." + dec : "");
}

// "2026-11-15" → "15 nov"
function day(date) {
  const [, m, d] = String(date ?? "").split("-").map(Number);
  return m && d ? `${d} ${MES[m - 1] ?? ""}` : String(date ?? "");
}

// Los filtros de bk insights que pide el rango elegido: --since (el día local, inclusivo) o nada para todo
function rangeArgs(i, now = new Date()) {
  const r = RANGES[i];
  if (!r?.days) return [];
  const d = new Date(now.getFullYear(), now.getMonth(), now.getDate() - (r.days - 1));
  const pad = (n) => String(n).padStart(2, "0");
  return ["--since", `${d.getFullYear()}-${pad(d.getMonth() + 1)}-${pad(d.getDate())}`];
}

// La fila que queda al apretar una tecla, sin salirse de la lista
function step(sel, key, n) {
  if (!n) return 0;
  const last = n - 1;
  switch (key) {
    case "down": case "j": return Math.min(last, sel + 1);
    case "up": case "k": return Math.max(0, sel - 1);
    case "home": return 0;
    case "end": return last;
    case "pagedown": return Math.min(last, sel + PAGE);
    case "pageup": return Math.max(0, sel - PAGE);
    default: return sel;
  }
}

// La lista siguiente (o la anterior con shift-tab), dando la vuelta
function nextSection(i, back) {
  const n = SECTIONS.length;
  return (i + (back ? -1 : 1) + n) % n;
}

// Lo que se dibuja, sacado de lo que devuelve bk _hub insights (sin cuentas: solo formato)
function insightsModel(d) {
  d = d ?? {};
  const sum = d.summary ?? {}, cov = sum.coverage ?? {}, prs = d.prs ?? {}, none = !prs.merged;
  const first = d.range?.first, last = d.range?.last;
  const f = d.filters ?? {};
  const header = [
    first && last ? `${day(first)} – ${day(last)}` : "sin consumo en el rango",
    cov.attributed_pct == null ? "sin tokens" : `${cov.attributed_pct} % de los tokens atribuidos`,
    ...["project", "provider", "model", "role"].filter((k) => f[k]).map((k) => f[k]),
  ].join(" · ");
  // in_store: cuántos PRs tiene pr_outcomes; 0 es que nadie los trajo de GitHub (distinto de PRs sin consumo atribuido)
  const noPr = prs.in_store === 0 ? "sin PRs en el store: bk insights efficiency --refresh los trae" : "sin PRs mergeados con consumo";
  const kpis = [
    { label: "Tokens por PR", value: none ? "—" : human(prs.tokens_avg), detail: none ? noPr : plural(prs.merged, "PR mergeado", "PRs mergeados") },
    { label: "Costo por PR", value: none ? "—" : money(prs.cost_avg), detail: none ? noPr : prs.cost_excluded ? `${prs.cost_excluded} sin tarifa, fuera del promedio` : "≈ API" },
    { label: "Rondas por PR", value: none ? "—" : String(prs.rounds_avg), detail: none ? noPr : "reviews en GitHub o sesiones de review" },
    { label: "Tokens", value: human(sum.tokens?.total), detail: plural(sum.events ?? 0, "evento", "eventos") },
    { label: "Costo ≈ API", value: money(sum.cost_usd), detail: sum.cost_unpriced_tokens ? `más ${human(sum.cost_unpriced_tokens)} tokens sin tarifa` : null },
  ];
  const days = (Array.isArray(d.days) ? d.days : []).filter((r) => /^\d{4}-\d{2}-\d{2}$/.test(r.period));
  const metric = days.some((r) => r.cost_usd != null) ? "cost" : "tokens";
  const series = { metric, points: days.map((r) => ({ date: r.period, value: metric === "cost" ? r.cost_usd : r.tokens })) };
  const table = (rows, name, detail) => {
    rows = Array.isArray(rows) ? rows : [];
    const max = Math.max(0, ...rows.map((r) => Number(r.tokens) || 0));
    return rows.map((r) => ({ name: name(r), detail: detail(r), tokens: human(r.tokens), cost: money(r.cost_usd), share: max > 0 ? r.tokens / max : 0 }));
  };
  const sid = (k) => (String(k).startsWith("(") ? String(k) : String(k).slice(0, 8));
  const tables = {
    models: table(d.models, (r) => r.key, () => null),
    roles: table(d.roles, (r) => r.key, () => null),
    sessions: table(d.sessions, (r) => sid(r.key), (r) => [r.project, r.role].filter(Boolean).join(" · ")),
  };
  const notes = [
    ...(d.unwired ?? []).map((h) => `${h} está en uso y no se ingiere: su consumo no cuenta`),
    ...((d.unpriced ?? []).length ? [`Sin tarifa (N/D): ${d.unpriced.map((u) => u.model).join(", ")}`] : []),
    ...(d.errors ?? []),
  ];
  return { header, kpis, series, tables, notes, empty: d.state === "empty" ? NO_DATA : null };
}

export default class Stats extends View {
  init(_p, cx) {
    this.data = null;
    this.error = null;
    this.loading = false;
    this.hover = null;   // el día bajo el puntero
    this.section = 0;    // la lista con el foco del teclado
    this.sel = [0, 0, 0];
    this.range = 0;
    this.handle = cx.focus_handle();
    this.handle.focus();
    cx.timer.after(300, () => this.handle.focus());
    this.load(cx, false);
  }

  // fresh: ingiere antes y no mira lo guardado (bk lo guarda 60 s)
  load(cx, fresh) {
    if (this.loading) { this.again = { fresh: fresh || this.again?.fresh }; return; }   // se pide otra vez al terminar esta
    this.loading = true;
    const range = this.range;
    cx.spawn(async (cx) => {
      let data = null, error = null;
      try {
        data = await bk(["_hub", "insights", ...rangeArgs(range), ...(fresh ? ["--fresh"] : [])], { json: true, timeout: fresh ? 200000 : 60000 });
      } catch (e) { error = String(e?.message ?? e); }
      this.loading = false;
      if (range !== this.range || this.again) {   // cambió el rango (o pidieron otra): esa respuesta ya no es la que se pide
        const again = this.again;
        this.again = null;
        this.load(cx, Boolean(again?.fresh));
        return;
      }
      if (data) { this.data = data; this.sel = [0, 0, 0]; }
      this.error = error;
      cx.notify();
    });
  }

  card(t, k) {
    return v_flex().flex_1().min_w(0).px(16).py(14).gap(4).rounded(10).border_1().border_color(t.border).bg(t.background)
      .child(div().text_size(10.5).font_semibold().text_color(t.dim).child(k.label.toUpperCase()))
      .child(div().flex_none().text_size(28).font_semibold().text_color(k.value === "N/D" || k.value === "—" ? t.dim : t.foreground).child(k.value))
      .when(Boolean(k.detail), (el) => el.child(div().truncate().text_size(11).text_color(t.dim).child(k.detail)));
  }

  // Una barra por día, tan alta como su costo (o sus tokens si ningún día tiene tarifa); el último día en el color de acento
  chart(t, m) {
    const pts = m.series.points;
    if (!pts.length) return null;
    const fmt = (v) => (m.series.metric === "cost" ? money(v) : `${human(v)} tokens`);
    const max = Math.max(...pts.map((p) => Number(p.value) || 0)), top = pts.find((p) => p.value === max);
    const on = this.hover != null ? pts[this.hover] : null;
    return v_flex().flex_1().min_h(150).px(16).pt(14).pb(12).gap(10).rounded(10).border_1().border_color(t.border).bg(t.background)
      .child(h_flex().flex_none().items_center().gap(8)
        .child(div().flex_1().text_size(10.5).font_semibold().text_color(t.dim).child(`SERIE DIARIA · ${m.series.metric === "cost" ? "COSTO ≈ API" : "TOKENS"}`))
        .child(div().flex_none().text_size(11.5).text_color(on ? t.foreground : t.dim).child(on ? `${day(on.date)} · ${fmt(on.value)}` : "por día")))
      .child(h_flex().flex_1().min_h(0).gap(4).items_stretch().children(pts.map((p, i) => {
        const last = i === pts.length - 1, pct = max > 0 ? Math.round((p.value / max) * 1000) / 10 : 0;
        return v_flex().id(`day-${i}`).flex_1().min_w(0).justify_end()
          .on_hover((hovered, cx) => {
            const next = hovered ? i : this.hover === i ? null : this.hover;
            if (next !== this.hover) { this.hover = next; cx.notify(); }
          })
          .child(div().w_full().h(`${pct}%`).min_h(2).rounded_t(3)
            .bg(p.value > 0 ? (last || this.hover === i ? t.accent : t.accent + "66") : t.border));
      })))
      .child(h_flex().flex_none().text_size(11).text_color(t.dim)
        .child(div().flex_1().child(day(pts[0].date)))
        .child(div().flex_none().child(max > 0 ? `máximo ${fmt(max)} · ${day(top?.date)}` : "sin uso en estos días"))
        .child(div().flex_1().text_right().child(day(pts[pts.length - 1].date))));
  }

  // Una lista con el teclado: nombre, barra según sus tokens, tokens y costo. La fila elegida solo se marca en la lista con el foco
  list(t, idx, title, rows) {
    const focus = this.section === idx, sel = Math.min(this.sel[idx], Math.max(rows.length - 1, 0));
    const start = Math.max(0, Math.min(sel - Math.floor(ROWS / 2), rows.length - ROWS));
    const shown = rows.slice(start, start + ROWS);
    return v_flex().id(`list-${idx}`).flex_1().min_w(0).px(16).pt(14).pb(10).gap(8).rounded(10).border_1()
      .border_color(focus ? t.accent : t.border).bg(t.background)
      .child(h_flex().flex_none().gap(8).text_size(10.5).text_color(t.dim)
        .child(div().flex_1().font_semibold().text_color(focus ? t.accent : t.dim).child(title.toUpperCase()))
        .when(rows.length > ROWS, (el) => el.child(div().flex_none().child(`${sel + 1} de ${rows.length}`))))
      .child(v_flex().h(ROWS * ROW).text_size(12.5)
        .when(!rows.length, (el) => el.child(div().h(ROW).flex().items_center().text_color(t.dim).child("Sin datos en este rango.")))
        .children(shown.map((r, i) => {
          const on = focus && start + i === sel;
          return h_flex().flex_none().h(ROW).gap(10).items_center().px(6).rounded(6).bg(on ? t.raised : "transparent")
            .child(v_flex().w(130).flex_none().min_w(0)
              .child(div().truncate().text_color(t.foreground).child(String(r.name ?? "?")))
              .when(Boolean(r.detail), (el) => el.child(div().truncate().text_size(10).text_color(t.dim).child(r.detail))))
            .child(div().flex_1().min_w(24).h(6).rounded(3).bg(t.raised)
              .child(div().h_full().w(`${Math.max(1, Math.round(r.share * 100))}%`).rounded(3).bg(t.accent)))
            .child(div().w(46).flex_none().text_right().text_color(t.muted).child(r.tokens))
            .child(div().w(64).flex_none().text_right().text_color(r.cost === "N/D" ? t.dim : t.foreground).child(r.cost));
        })));
  }

  body(t, m) {
    if (!this.data) return div().flex_1().px(4).py(8).text_size(13).text_color(this.error ? t.blocked : t.dim).child(this.error ?? "Leyendo…");
    if (m.empty) return div().flex_1().px(4).py(8).text_size(13).text_color(t.dim).child(m.empty);
    return v_flex().flex_1().min_h(0).gap(10)
      .children(m.notes.map((n) => div().flex_none().truncate().text_size(11.5).text_color(t.muted).child("⚠ " + n)))
      .child(h_flex().flex_none().gap(10).items_stretch().children(m.kpis.map((k) => this.card(t, k))))
      .children([this.chart(t, m)].filter(Boolean))
      .child(h_flex().flex_none().gap(10).items_start().children(SECTIONS.map(([key, title], i) => this.list(t, i, title, m.tables[key]))));
  }

  key(e, cx) {
    const k = e.key, mod = e.modifiers ?? {}, m = insightsModel(this.data);
    if (k === "escape" || k === "q") return closeOverlay(props()?.overlay);
    if (k === "r" && mod.control) { this.load(cx, true); cx.stop_propagation(); cx.notify(); return; }
    if (k === "f" && !mod.control) {
      this.range = (this.range + 1) % RANGES.length;
      this.data = null;
      this.load(cx, false);
      cx.notify();
      return;
    }
    if (k === "tab") { this.section = nextSection(this.section, mod.shift); cx.stop_propagation(); cx.notify(); return; }
    const rows = m.tables[SECTIONS[this.section][0]];
    const next = step(this.sel[this.section], k, rows.length);
    if (next !== this.sel[this.section]) { this.sel[this.section] = next; cx.notify(); }
  }

  render() {
    const t = theme(), m = insightsModel(this.data);
    const hint = (k, what) => h_flex().flex_none().gap(6).items_center().child(chips(t, k)).child(what);
    return v_flex().id("bk-stats").track_focus(this.handle).size_full().min_h(0).p(16).gap(10).bg(t.popover)
      .on_key_down((e, cx) => this.key(e, cx))
      .child(h_flex().flex_none().h(22).gap(8).items_center()
        .child(div().flex_none().size(8).rounded_full().bg(this.error ? t.blocked : t.accent))
        .child(div().flex_none().text_size(13).font_semibold().text_color(t.foreground).child("Insights"))
        .child(div().flex_1().min_w(0).truncate().text_size(12).text_color(t.dim)
          .child(this.loading && this.data ? "contando de nuevo…" : this.data ? `${RANGES[this.range].label} · ${m.header}` : ""))
        .when(Boolean(this.error && this.data), (el) => el.child(div().flex_none().max_w(420).truncate().text_size(11.5).text_color(t.blocked).child(this.error ?? ""))))
      .child(this.body(t, m))
      .child(h_flex().flex_none().h(26).px(4).gap(14).items_center().text_size(11).text_color(t.dim)
        .child(hint("escape", "cerrar")).child(hint("tab", "otra lista")).child(hint("down", "mover")).child(hint("f", "rango"))
        .child(hint("ctrl-r", "ingerir y contar de nuevo"))
        .child(div().flex_1().min_w(0).truncate().text_right().child("Costo ≈ API: con suscripción es una referencia, no una factura.")));
  }
}
