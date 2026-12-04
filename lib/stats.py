#!/usr/bin/env python3
"""bk stats (alt+u): estadísticas de uso de Claude Code, a lo Gentle Shell 4.

Overview: mapa de actividad del último año, modelo favorito, sesiones, días activos, tokens,
costo (≈ API, equivalente por API), rachas. Models: tokens y costo por modelo. Session: hoy y este proyecto.

Los números salen del store de Insights (lib/insights_store.py, ADR-004): antes de leerlo ingiere lo nuevo. No tiene
caché propia (#111): si el store no se puede leer, avisa por stderr y sale con 1.
Teclas: tab / ←→ pestañas · r recargar · q/esc salir.   --json: imprime el resumen.
"""
import curses, json, os, sys
from collections import defaultdict
from datetime import date, timedelta

HERE = os.path.dirname(os.path.realpath(__file__))
sys.path.insert(0, HERE)
from usage import cost  # precios: una sola fuente
import gentle as G  # noqa: E402

QUIJOTE = 500_000  # tokens aproximados de Don Quijote


def money(x):
    """USD con centavos; None (nada con tarifa) es N/D, nunca $0.00."""
    return "N/D" if x is None else f"${x:,.2f}"


def summary_store(project=None):
    """El mismo resumen desde el store de Insights (ADR-004, decisión 1). No ingiere: de eso se ocupa main/recargar.
    Las sesiones salen de los eventos con session_id (la caché cuenta cada archivo de transcript, subagentes
    incluidos, y los 60 días de backfill no tienen sesión)."""
    import insights as I
    import insights_store as S
    conn = S.connect()
    try:
        groups = I.claude_groups(conn)
        sessions = I.claude_sessions(conn)
    finally:
        conn.close()
    rows = ((day, model, proj, g["n"], {k: g[k] for k in ("in", "out", "cw5", "cw1h", "cr")})
            for (day, model, proj), g in groups.items())
    return summary_rows(rows, sessions, project)


def summary_rows(rows, sessions, project=None):
    """rows: (día, modelo, proyecto, mensajes, {in, out, cw5, cw1h, cr}); sessions: [(inicio, fin)] en segundos."""
    keys = ("in", "out", "cw5", "cw1h", "cr")
    per_day = defaultdict(lambda: {"tokens": 0, "cost": None})   # cost None = N/D: nada con tarifa
    models = defaultdict(lambda: {"tokens": 0, "cost": None, "msgs": 0})   # cost None = N/D
    tot = dict.fromkeys(keys, 0)
    total_cost = None
    today = date.today().isoformat()
    today_t = {"tokens": 0, "cost": None}
    proj_t = {"tokens": 0, "cost": None}
    for day, model, proj, n, u in rows:
        c = cost(model, u, day)   # el precio vigente ese día; None (N/D) sin tarifa
        tk = u["in"] + u["out"] + u["cw5"] + u["cw1h"] + u["cr"]
        per_day[day]["tokens"] += tk
        models[model]["tokens"] += tk
        models[model]["msgs"] += n
        if c is not None:
            per_day[day]["cost"] = (per_day[day]["cost"] or 0.0) + c
            models[model]["cost"] = (models[model]["cost"] or 0.0) + c
        for k in keys:
            tot[k] += u[k]
        if day == today:
            today_t["tokens"] += tk
        if project and (proj == project or proj.startswith(project + "#")):
            proj_t["tokens"] += tk
        if c is not None:
            total_cost = (total_cost or 0.0) + c
            if day == today:
                today_t["cost"] = (today_t["cost"] or 0.0) + c
            if project and (proj == project or proj.startswith(project + "#")):
                proj_t["cost"] = (proj_t["cost"] or 0.0) + c
    days = sorted(per_day)
    active = set(days)
    # Rachas de días seguidos con actividad
    longest = cur = 0
    prev = None
    for d in days:
        dd = date.fromisoformat(d)
        cur = cur + 1 if prev and dd - prev == timedelta(days=1) else 1
        longest = max(longest, cur)
        prev = dd
    streak, d = 0, date.today()
    if d.isoformat() not in active:
        d -= timedelta(days=1)
    while d.isoformat() in active:
        streak += 1; d -= timedelta(days=1)
    span = (date.today() - date.fromisoformat(days[0])).days + 1 if days else 0
    sess = sessions
    longest_s = max((e - s for s, e in sess), default=0)
    fav = max(models.items(), key=lambda kv: kv[1]["msgs"])[0] if models else "—"
    busiest = max(per_day.items(), key=lambda kv: kv[1]["tokens"])[0] if per_day else "—"
    return {
        "per_day": dict(per_day), "models": dict(models), "tokens": tot, "total_tokens": sum(tot.values()),
        "cost": total_cost, "favorite": fav, "sessions": len(sess), "active_days": len(active),
        "span_days": span, "busiest": busiest, "longest_streak": longest, "current_streak": streak,
        "longest_session": longest_s, "today": today_t, "project": proj_t,
    }


def human(n):
    for u, d in (("B", 1e9), ("M", 1e6), ("k", 1e3)):
        if n >= d:
            return f"{n / d:.1f}{u}" if n < 10 * d else f"{n / d:.0f}{u}"
    return str(int(n))


def model_name(m):
    m = m.replace("claude-", "")
    for fam in ("opus", "sonnet", "haiku", "fable"):
        if m.startswith(fam):
            return (fam + " " + m[len(fam):].strip("-").replace("-", ".")).strip()
    return m


MONTHS = ["Ene", "Feb", "Mar", "Abr", "May", "Jun", "Jul", "Ago", "Sep", "Oct", "Nov", "Dic"]


def ui(scr, get, project):
    curses.curs_set(0)
    curses.use_default_colors()
    A = G.curses_attrs(shades=5)  # shade0..4: de "nada" a "mucho", de tint a rose
    ROSE, PETAL, MUTED, TEXT, AMBER = (A[k] for k in ("rose", "petal", "muted", "text", "amber"))
    tabs, tab = ["Overview", "Models", "Session"], 0
    s = get()
    while True:
        H, W = scr.getmaxyx()
        scr.erase()
        scr.addnstr(0, 1, "✿ Stats", W - 2, ROSE | curses.A_BOLD)
        x = 2
        for i, t in enumerate(tabs):
            label = f"[{t}]" if i == tab else f" {t} "
            scr.addnstr(1, x, label, W - x - 1, (PETAL | curses.A_BOLD) if i == tab else MUTED)
            x += len(label) + 2
        y = 3
        if tab == 0:
            # Mapa de actividad: 53 semanas x 7 días, terminando hoy
            weeks = max(10, min(53, (W - 10) // 2))
            end = date.today()
            start = end - timedelta(days=end.weekday() + 7 * (weeks - 1))
            vals = [v["tokens"] for v in s["per_day"].values()] or [1]
            hi = sorted(vals)[int(len(vals) * 0.95)] if len(vals) > 1 else vals[0]
            last_m = None
            for w in range(weeks):
                d0 = start + timedelta(days=7 * w)
                if d0.month != last_m:
                    scr.addnstr(y, 8 + 2 * w, MONTHS[d0.month - 1], max(0, W - 9 - 2 * w), MUTED)
                    last_m = d0.month
            for dow, lab in ((0, "Lun"), (2, "Mié"), (4, "Vie")):
                scr.addnstr(y + 1 + dow, 2, lab, 4, MUTED)
            for w in range(weeks):
                for dow in range(7):
                    d = start + timedelta(days=7 * w + dow)
                    if d > end:
                        continue
                    tk = s["per_day"].get(d.isoformat(), {}).get("tokens", 0)
                    lvl = 0 if tk == 0 else min(4, 1 + int(3 * tk / max(hi, 1)))
                    ch = "·" if lvl == 0 else "█"
                    if y + 1 + dow < H - 1 and 8 + 2 * w < W - 1:
                        scr.addnstr(y + 1 + dow, 8 + 2 * w, ch, 1, A[f"shade{lvl}"])
            y += 9
            scr.addnstr(y, 8, "Menos ", W - 9, MUTED)
            for i in range(1, 5):
                scr.addnstr(y, 14 + 2 * (i - 1), "█", 1, A[f"shade{i}"])
            scr.addnstr(y, 23, "Más", W - 24, MUTED)
            y += 2
            t = s["tokens"]
            left = [("Modelo favorito", model_name(s["favorite"])), ("Sesiones", str(s["sessions"])),
                    ("Días activos", f"{s['active_days']}/{s['span_days']}"), ("Día más activo", s["busiest"]),
                    ("Tokens", f"in {human(t['in'])} · out {human(t['out'])} · cache read {human(t['cr'])}"
                               f" · cache write {human(t['cw5'] + t['cw1h'])}"),
                    ("Costo (≈ API)", money(s['cost']))]
            ls = s["longest_session"]
            right = [("Tokens totales", human(s["total_tokens"])), ("Sesión más larga", f"{int(ls // 3600)}h{int(ls % 3600 // 60):02d}m"),
                     ("Racha más larga", f"{s['longest_streak']} días"), ("Racha actual", f"{s['current_streak']} días")]
            for i, (k, v) in enumerate(left):
                if y + i < H - 2:
                    scr.addnstr(y + i, 2, f"{k:<16}", 16, MUTED)
                    scr.addnstr(y + i, 19, v, max(0, W - 21), TEXT)
            rx = max(60, W - 40)
            if rx + 30 < W:
                for i, (k, v) in enumerate(right):
                    scr.addnstr(y + i, rx, f"{k:<17}", 17, MUTED)
                    scr.addnstr(y + i, rx + 18, v, W - rx - 19, TEXT)
            y += len(left) + 1
            if y < H - 2:
                x_ = s["total_tokens"] / QUIJOTE
                scr.addnstr(y, 2, f"✿ Son ~{x_:,.0f} veces los tokens del Quijote.", W - 3, ROSE)
        elif tab == 1:
            rows = sorted(s["models"].items(), key=lambda kv: -(kv[1]["cost"] or 0.0))
            total = sum(v["tokens"] for _, v in rows) or 1
            scr.addnstr(y, 2, f"{'modelo':<16}{'tokens':>10}{'costo':>12}{'resp':>8}   uso", W - 3, MUTED)
            for i, (m, v) in enumerate(rows, 1):
                if y + i >= H - 2:
                    break
                bar = "█" * max(1, int(20 * v["tokens"] / total))
                scr.addnstr(y + i, 2, f"{model_name(m):<16}{human(v['tokens']):>10}{money(v['cost']):>12}"
                                      f"{v['msgs']:>8}   ", W - 3, TEXT)
                scr.addnstr(y + i, 50, bar, max(0, W - 51), PETAL)
        else:
            rows = [("Hoy", s["today"]), (f"Proyecto {project}" if project else "Proyecto", s["project"])]
            for i, (k, v) in enumerate(rows):
                scr.addnstr(y + i * 2, 2, f"{k:<28}", 28, MUTED)
                scr.addnstr(y + i * 2, 30, f"{human(v['tokens'])} tokens · {money(v['cost'])}", W - 31, TEXT)
            scr.addnstr(y + 5, 2, "Precios: tabla model_prices del store, con el precio de cada día (≈ API; con suscripción no se cobra así; N/D = sin tarifa).",
                        W - 3, MUTED)
        scr.addnstr(H - 1, 1, "tab/←→ pestañas · r recargar · esc cerrar", W - 2, MUTED)
        scr.refresh()
        k = scr.getch()
        if k in (ord("q"), 27):
            return
        if k in (9, curses.KEY_RIGHT, ord("l")):
            tab = (tab + 1) % len(tabs)
        elif k in (curses.KEY_LEFT, ord("h"), curses.KEY_BTAB):
            tab = (tab - 1) % len(tabs)
        elif k == ord("r"):
            s = get(refresh=True)


def main():
    proj = None
    top = os.environ.get("BK_PROJECT")
    if top:
        proj = os.path.basename(top.rstrip("/"))
    import argparse
    import insights as I
    ingest = argparse.Namespace(no_ingest=False)
    I.ingest_first(ingest)   # la ingesta corre antes de la consulta de una persona, no en el hub (2026-12-02)
    try:
        last = [summary_store(proj)]
    except Exception as ex:   # sin store no hay números de reserva (#111): el aviso, y no se abre la pantalla
        print(f"bk stats: no pude leer el store de Insights ({ex}): corré bk insights doctor", file=sys.stderr)
        sys.exit(1)
    if "--json" in sys.argv:
        s = last[0]
        s.pop("per_day")
        print(json.dumps(s, indent=1, default=str))
        return

    def get_ui(refresh=False):
        if refresh:
            I.ingest_first(ingest, quiet=True)   # dentro de curses un aviso por stderr ensuciaría la pantalla
            try:
                last[0] = summary_store(proj)
            except Exception:   # la pantalla sigue con lo último que pudo leer
                pass
        return last[0]
    curses.wrapper(ui, get_ui, proj)


if __name__ == "__main__":
    main()
