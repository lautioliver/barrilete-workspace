#!/usr/bin/env python3
"""Consultas de BK Insights sobre el store (ADR-004, #127): la capa de consulta de `bk insights`.

    bk insights summary                       tokens, costo ≈ API y cobertura del período
    bk insights trend --group-by day|week     lo mismo por día o semana (lunes), en hora local
    bk insights breakdown --by model|provider|role|project|session
    bk insights export --format json|csv      eventos y vínculos: es el backup de la decisión 3 del ADR
    bk insights doctor                        qué tan completo y sano está el store
    bk insights mark <ref> "<nota>"           marca un cambio (un commit, un ADR, una lección aceptada) en el store
    bk insights marks                         las marcas guardadas
    bk insights compare --before R --after R  dos períodos (o --around <marca>): tokens y costo por PR mergeado
    bk insights ingest | attribute            los de lib/insights_store.py

Filtros comunes (summary, trend, breakdown, export): --since y --until (AAAA-MM-DD, días locales, inclusivos),
--project, --provider, --model y --role (el rol sale del vínculo vigente de attribution_links; `sin-atribuir` es lo
que no tiene rol). Todos aceptan --json y --no-ingest.

`compare` (#110): para cada período, tokens y costo ≈ API por PR mergeado con `n`, p50 y p90 (solo con n ≥ 20), la cobertura
y la mezcla de roles y modelos. Va con un aviso fijo (correlación, no causalidad) y no saca conclusiones: con n < 20 de un lado dice
«muestra insuficiente» y no da un porcentaje. Se reproduce desde un export (`--from-export`), sin tocar el store.

La ingesta incremental corre antes de cada consulta (`efficiency` atribuye además las sesiones nuevas). Si el lock del store está tomado (otra ingesta o una atribución),
avisa por stderr y consulta igual, sin esperar; --no-ingest la saltea. El pie de tmux y el hub leen el store sin
ingerir (decidido por @lautioliver, 2026-12-02).

El costo ≈ API se calcula por grupos de (día local, modelo) con el precio fechado de lib/prices.py. Sin tarifa (o sin
modelo, o sin fecha) es N/D, nunca 0: esos tokens se cuentan aparte (`cost_unpriced_tokens`) y no suman al costo.
Lo no atribuido y los modelos desconocidos se muestran con su nombre: `(sin atribuir)` y `(desconocido)`.
"""
import argparse
import csv
import fcntl
import glob
import json
import math
import os
import re
import sqlite3
import subprocess
import sys
import tempfile
from datetime import date, datetime, timedelta, timezone

HERE = os.path.dirname(os.path.realpath(__file__))
sys.path.insert(0, HERE)
import insights_store as S  # noqa: E402
import prices  # noqa: E402

UNKNOWN, UNATTRIBUTED, NO_DATE = "(desconocido)", "(sin atribuir)", "(sin fecha)"
NO_ROLE = "sin-atribuir"   # el valor de --role para lo que no tiene rol
LINK_COLUMNS = ("id", "session_id", "project", "task_id", "role", "issue", "pr", "level", "method", "evidence", "ts",
                "superseded_at")
HARNESSES = ("claude-code", "codex", "gemini")
INGESTED = {"claude-code", "codex"}   # los que tienen adapter en insights_store / insights_codex
# El instante en cubos de 15 minutos (UTC): bastan para llevarlo al día local con cualquier zona horaria y el store
# agrupa 100k eventos sin una fila por evento. «2026-11-20T12:» + cuarto de hora.
BUCKET = "substr(e.occurred_at, 1, 14) || (CAST(substr(e.occurred_at, 15, 2) AS INTEGER) / 15)"
JOIN = "FROM usage_events e LEFT JOIN attribution_links l ON l.session_id = e.session_id AND l.superseded_at IS NULL"

MARK_COLUMNS = ("id", "ref", "kind", "note", "day", "created_at")
PR_COLUMNS = ("project", "pr", "issue", "state", "merged_at", "fetched_at", "title", "created_at", "reviews", "blockers")
PRICE_COLUMNS = ("provider", "model", "category", "usd_per_million", "valid_from", "source")
MIN_N = 20            # con menos PRs por lado no se da p50, p90 ni un porcentaje
DEFAULT_WINDOW = 14   # los días de cada lado de --around
MAX_REF, MAX_NOTE = 200, 500
NOTICE = ("Correlación, no causalidad: que dos períodos difieran no prueba que el cambio marcado lo causó. "
          "Este informe no saca conclusiones.")

USAGE = """uso: bk insights <subcomando> [opciones]
  summary                                tokens, costo ≈ API y cobertura
  trend --group-by day|week              consumo por día o semana (lunes), en hora local, con las marcas
  breakdown --by model|provider|role|project|session
  export --format json|csv [--table events|links|marks|pr_outcomes]   backup: eventos, vínculos, marcas, PRs y precios (csv: una tabla por vez)
  mark <ref> "<nota>" [--at AAAA-MM-DD] [--kind commit|adr|lesson|other]   marca un cambio; marks las lista
  compare --before AAAA-MM-DD..AAAA-MM-DD --after AAAA-MM-DD..AAAA-MM-DD   tokens y costo por PR mergeado en cada período
          | --around <marca> [--window N]   (14 días a cada lado; el día de la marca es del «después»)
          [--from-export ARCHIVO] reproduce desde un export
  efficiency --unit pr   (ingiere y atribuye antes) por PR mergeado: tokens, costo ≈ API, rondas, desvíos y lecciones (bk metrics es su alias)
  compare y efficiency leen los PRs de pr_outcomes (misma unidad: el issue con todos sus PRs) y comparten:
          --repo R       solo los PRs y las sesiones de ese repo (R: el nombre del repo de GitHub, OWNER/REPO o la carpeta del proyecto)
          --refresh      trae de gh los PRs a pr_outcomes antes (los de --repo; sin él, los de los proyectos del store)
  doctor                                 cobertura por fuente, harnesses sin ingesta, errores, conciliaciones, modelos sin tarifa
  ingest | attribute                     guardar el consumo / atribuir las sesiones (insights_store.py)
Filtros: --since AAAA-MM-DD  --until AAAA-MM-DD (días locales, inclusivos)  --project P  --provider P  --model M
         --role R (sin-atribuir: lo sin rol)
Todos: --json  --no-ingest (no ingerir antes de consultar). Si la ingesta está tomada, avisa y consulta igual."""


class Parser(argparse.ArgumentParser):
    def error(self, message):
        print(f"bk insights: {message}\n{USAGE}", file=sys.stderr)
        sys.exit(2)


def _day(text):
    try:
        d = datetime.strptime(text, "%Y-%m-%d").date()
        if not 1971 <= d.year <= 2999:   # fuera de lo que el store puede tener (y de lo que astimezone() aguanta)
            raise ValueError(text)
        return d
    except ValueError:
        raise argparse.ArgumentTypeError(f"fecha inválida «{text}» (AAAA-MM-DD)")


def _range(text):
    parts = text.split("..")
    if len(parts) != 2:
        raise argparse.ArgumentTypeError(f"rango inválido «{text}» (AAAA-MM-DD..AAAA-MM-DD)")
    lo, hi = _day(parts[0]), _day(parts[1])
    if lo > hi:
        raise argparse.ArgumentTypeError(f"rango al revés «{text}»: el primer día es posterior al segundo")
    return lo, hi


def build_parser():
    common = Parser(add_help=False)
    common.add_argument("--json", action="store_true")
    common.add_argument("--no-ingest", action="store_true", dest="no_ingest")
    dims = Parser(add_help=False)
    for f in ("project", "provider", "model", "role"):
        dims.add_argument(f"--{f}")
    filt = Parser(add_help=False, parents=[dims])
    filt.add_argument("--since", type=_day)
    filt.add_argument("--until", type=_day)
    p = Parser(prog="bk insights", add_help=False)
    sub = p.add_subparsers(dest="cmd", required=True)
    sub.add_parser("summary", parents=[common, filt], add_help=False)
    t = sub.add_parser("trend", parents=[common, filt], add_help=False)
    t.add_argument("--group-by", choices=("day", "week"), default="day", dest="group_by")
    b = sub.add_parser("breakdown", parents=[common, filt], add_help=False)
    b.add_argument("--by", choices=("model", "provider", "role", "project", "session"), required=True)
    x = sub.add_parser("export", parents=[common, filt], add_help=False)
    x.add_argument("--format", choices=("json", "csv"), default="json")
    x.add_argument("--table", choices=("events", "links", "marks", "pr_outcomes"))
    sub.add_parser("doctor", parents=[common], add_help=False)
    prs_src = Parser(add_help=False)   # compare y efficiency leen los PRs de pr_outcomes: los mismos flags
    prs_src.add_argument("--repo")
    prs_src.add_argument("--refresh", action="store_true")
    e = sub.add_parser("efficiency", parents=[common, filt, prs_src], add_help=False)
    e.add_argument("--unit", choices=("pr",), required=True)
    m = sub.add_parser("mark", parents=[common], add_help=False)
    m.add_argument("ref")
    m.add_argument("note")
    m.add_argument("--at", type=_day)
    m.add_argument("--kind", choices=("commit", "adr", "lesson", "other"))
    sub.add_parser("marks", parents=[common], add_help=False)
    c = sub.add_parser("compare", parents=[common, dims, prs_src], add_help=False)
    c.add_argument("--before", type=_range)
    c.add_argument("--after", type=_range)
    c.add_argument("--around")
    c.add_argument("--window", type=int)
    c.add_argument("--from-export", dest="from_export")
    return p


# ---------- ingesta previa y conexión ----------

def ingest_first(args, quiet=False):
    """La ingesta incremental antes de consultar. Con el lock tomado avisa y sigue; si falla, avisa y sigue (quiet:
    sin avisar, para la pantalla de curses de `bk stats`)."""
    if args.no_ingest:
        return
    say = (lambda *a, **k: None) if quiet else print
    d = S.insights_dir()
    S._private_dir(d)
    fd = os.open(os.path.join(d, "usage.lock"), os.O_CREAT | os.O_RDWR, 0o600)
    try:
        try:
            fcntl.flock(fd, fcntl.LOCK_EX | fcntl.LOCK_NB)
        except OSError:
            say("bk insights: otra ingesta en curso: consulto el store sin ingerir lo nuevo", file=sys.stderr)
            return
        conn = None
        try:
            conn = S.connect()
            S._ingest(conn)
            if getattr(args, "cmd", None) == "efficiency":   # la fila de un PR necesita los vínculos de las sesiones nuevas (el pie y el hub no atribuyen)
                import insights_attribution   # perezoso: él importa el store
                insights_attribution.attribute(conn)
        except Exception as ex:   # best-effort, como la ingesta a pedido: se consulta lo que hay
            say(f"bk insights: la ingesta falló ({ex}): consulto lo que ya está en el store", file=sys.stderr)
        finally:
            if conn:
                conn.close()
    finally:
        os.close(fd)


# ---------- filtros ----------

def local_start(d):
    """El instante UTC (como el occurred_at del store) en que empieza el día local d."""
    t = datetime(d.year, d.month, d.day).astimezone(timezone.utc)
    return t.strftime("%Y-%m-%dT%H:%M:%S.000Z")


def where(args):
    clauses, params = [], []
    if getattr(args, "since", None):
        clauses.append("e.occurred_at >= ?")
        params.append(local_start(args.since))
    if getattr(args, "until", None):
        clauses.append("e.occurred_at < ?")
        params.append(local_start(args.until + timedelta(days=1)))
    for col in ("project", "provider", "model", "harness"):   # harness: no es un flag de `bk insights`, lo usan bk tokens y bk stats
        v = getattr(args, col, None)
        if v is not None:
            clauses.append(f"e.{col} = ?")
            params.append(v)
    role = getattr(args, "role", None)
    if role in (NO_ROLE, UNATTRIBUTED):
        clauses.append("l.role IS NULL")
    elif role is not None:
        clauses.append("l.role = ?")
        params.append(role)
    return (" WHERE " + " AND ".join(clauses)) if clauses else "", params


def filters_of(args):
    out = {}
    for k in ("since", "until"):
        if getattr(args, k, None):
            out[k] = getattr(args, k).isoformat()
    for k in ("project", "provider", "model", "role"):
        if getattr(args, k, None) is not None:
            out[k] = getattr(args, k)
    return out


# ---------- agregación y costo ----------

_local_day = {}


def local_day_of(bucket):
    """El día local (AAAA-MM-DD) de un cubo de 15 minutos «2026-11-20T12:2»; None si el evento no tiene fecha."""
    if bucket is None:
        return None
    day = _local_day.get(bucket)
    if day is None:
        t = datetime(int(bucket[:4]), int(bucket[5:7]), int(bucket[8:10]), int(bucket[11:13]), int(bucket[14]) * 15,
                     tzinfo=timezone.utc)
        day = _local_day[bucket] = t.astimezone().date().isoformat()
    return day


def aggregate(conn, args, key_sql="''"):
    """Filas (cubo, modelo, clave, atribuido, calidad, eventos, in, out, cr, cw, cw1h): una por grupo, no por evento."""
    w, params = where(args)
    sql = (f"SELECT {BUCKET}, e.model, {key_sql}, COALESCE(l.level IN ('direct', 'inferred'), 0), e.quality, COUNT(*), "
           "COALESCE(SUM(e.input_tokens), 0), COALESCE(SUM(e.output_tokens), 0), COALESCE(SUM(e.cache_read_tokens), 0), "
           "COALESCE(SUM(e.cache_write_tokens), 0), COALESCE(SUM(e.cache_write_1h_tokens), 0) "
           f"{JOIN}{w} GROUP BY 1, 2, 3, 4, 5")
    return conn.execute(sql, params).fetchall()


def claude_groups(conn, since=None, until=None):
    """El consumo de Claude Code que leen `bk tokens` y `bk stats`: {(día local, modelo, proyecto): {"n", "in", "out",
    "cw5", "cw1h", "cr"}} entre dos días locales inclusivos (sin límites, todo el store). Sin modelo es «?», sin
    proyecto es «?» (como en los lectores de antes) y lo que no tiene fecha no entra: no es de ningún día."""
    args = argparse.Namespace(since=since, until=until, harness="claude-code")
    out = {}
    for bucket, model, project, _a, _q, n_, i, o, cr, cw, cw1h in aggregate(conn, args, "e.project"):
        day = local_day_of(bucket)
        if day is None:
            continue
        g = out.setdefault((day, model or "?", project or "?"), dict.fromkeys(("n", "in", "out", "cw5", "cw1h", "cr"), 0))
        g["n"] += n_
        g["in"] += i
        g["out"] += o
        g["cw5"] += max(cw - cw1h, 0)
        g["cw1h"] += cw1h
        g["cr"] += cr
    return out


def claude_sessions(conn):
    """[(inicio, fin)] en segundos de cada sesión de Claude Code (el primer y el último evento con su session_id)."""
    def secs(t):
        return datetime.fromisoformat(t.replace("Z", "+00:00")).astimezone(timezone.utc).timestamp()
    return [(secs(a), secs(b)) for a, b in conn.execute(
        "SELECT MIN(occurred_at), MAX(occurred_at) FROM usage_events WHERE harness = 'claude-code' "
        "AND session_id IS NOT NULL AND occurred_at IS NOT NULL GROUP BY session_id")]


class Totals:
    def __init__(self):
        self.events = self.i = self.o = self.cr = self.cw = 0
        self.cost = 0.0
        self.priced = self.unpriced = 0   # tokens con y sin tarifa
        self.models = set()               # los modelos de los grupos sin tarifa
        self.attributed = 0
        self.quality = {"reported": 0, "derived": 0, "backfill": 0}

    @property
    def tokens(self):
        return self.i + self.o + self.cr + self.cw

    @property
    def cost_usd(self):
        """None (N/D) si todo lo que tiene tokens quedó sin tarifa."""
        return None if self.unpriced and not self.priced else self.cost


def fold(rows, keyfn):
    """{etiqueta: Totals}. El costo se calcula una vez por (etiqueta, día, modelo): precio del día, o N/D."""
    groups = {}
    out = {}
    for bucket, model, key, attributed, quality, n, i, o, cr, cw, cw1h in rows:
        day = local_day_of(bucket)
        label = keyfn(key, day)
        if label is None:   # el keyfn descarta el grupo
            continue
        t = out.get(label)
        if t is None:
            t = out[label] = Totals()
        t.events += n
        t.i += i
        t.o += o
        t.cr += cr
        t.cw += cw
        t.quality[quality] = t.quality.get(quality, 0) + n
        if attributed:
            t.attributed += i + o + cr + cw
        g = groups.setdefault((label, day, model), [0, 0, 0, 0, 0, 0])
        g[0] += n
        g[1] += i
        g[2] += o
        g[3] += cr
        g[4] += cw
        g[5] += cw1h
    for (label, day, model), (n, i, o, cr, cw, cw1h) in groups.items():
        t = out[label]
        tokens = i + o + cr + cw
        c = None
        if day and model:
            c = prices.cost(model, {"in": i, "out": o, "cw5": max(cw - cw1h, 0), "cw1h": cw1h, "cr": cr}, day)
        if c is None:
            t.unpriced += tokens
            if tokens:
                t.models.add(model or UNKNOWN)
        else:
            t.cost += c
            t.priced += tokens
    return out


def _row(label, t, key="key"):
    return {key: label, "events": t.events, "tokens": t.tokens, "cost_usd": t.cost_usd, "unpriced_tokens": t.unpriced}


# ---------- formato ----------

def n(x):
    return f"{x:,}".replace(",", ".")


def usd(x):
    return "N/D" if x is None else "US$ " + f"{x:,.2f}".replace(",", "_").replace(".", ",").replace("_", ".")


def table(headers, rows):
    widths = [max(len(str(r[i])) for r in [headers] + rows) for i in range(len(headers))]
    lines = ["  ".join(str(c).ljust(w) if i == 0 else str(c).rjust(w) for i, (c, w) in enumerate(zip(r, widths)))
             for r in [headers] + rows]
    return "\n".join(lines)


def describe(filters):
    return " · ".join(f"{k} {v}" for k, v in filters.items()) or "todo el store"


# ---------- subcomandos ----------

def cmd_summary(conn, args):
    t = fold(aggregate(conn, args), lambda k, d: "")
    t = t.get("") or Totals()
    total = t.tokens
    res = {
        "filters": filters_of(args), "events": t.events,
        "tokens": {"input": t.i, "output": t.o, "cache_read": t.cr, "cache_write": t.cw, "total": total},
        "cost_usd": t.cost_usd if t.events else 0.0, "cost_unpriced_tokens": t.unpriced, "unpriced_models": sorted(t.models),
        "coverage": {"attributed_tokens": t.attributed, "unattributed_tokens": total - t.attributed,
                     "attributed_pct": round(100 * t.attributed / total, 1) if total else None,
                     "by_quality": {k: t.quality.get(k, 0) for k in ("reported", "derived", "backfill")}},
    }
    if args.json:
        print(json.dumps(res, ensure_ascii=False))
        return 0
    cov = res["coverage"]
    pct = "—" if cov["attributed_pct"] is None else f"{cov['attributed_pct']:.1f} %".replace(".", ",")
    print(f"✿ insights · {describe(res['filters'])}")
    print(f"eventos {n(t.events)} · tokens {n(total)} (entrada {n(t.i)} · salida {n(t.o)} · "
          f"caché leída {n(t.cr)} · caché escrita {n(t.cw)})")
    line = f"costo ≈ API: {usd(t.cost if t.priced or not t.unpriced else None)}"
    if t.unpriced:
        line += f" + N/D en {n(t.unpriced)} tokens sin tarifa ({', '.join(sorted(t.models))})"
    print(line)
    print(f"cobertura: {pct} de los tokens atribuidos a una tarea ({n(t.attributed)}) · "
          f"sin atribuir {n(cov['unattributed_tokens'])} · calidad: "
          + " · ".join(f"{cov['by_quality'][k]} {k}" for k in ("reported", "derived", "backfill")))
    return 0


def monday(day):
    d = date.fromisoformat(day)
    return (d - timedelta(days=d.weekday())).isoformat()


def marks_between(conn, since=None, until=None):
    """Las marcas (dicts) con día entre since y until (fechas, inclusivos), por día y orden de alta."""
    clauses, params = [], []
    if since:
        clauses.append("day >= ?")
        params.append(since.isoformat())
    if until:
        clauses.append("day <= ?")
        params.append(until.isoformat())
    w = (" WHERE " + " AND ".join(clauses)) if clauses else ""
    return [dict(zip(MARK_COLUMNS, r)) for r in
            conn.execute(f"SELECT {', '.join(MARK_COLUMNS)} FROM insight_marks{w} ORDER BY day, id", params)]


def cmd_trend(conn, args):
    week = args.group_by == "week"
    grouped = fold(aggregate(conn, args), lambda k, d: NO_DATE if d is None else (monday(d) if week else d))
    rows = [_row(p, grouped[p], "period") for p in sorted(grouped, key=lambda p: (p == NO_DATE, p))]
    marks = marks_between(conn, args.since, args.until)
    for r in rows:   # la marca sale en el período de su día (la semana, desde el lunes)
        r["marks"] = [m for m in marks if (monday(m["day"]) if week else m["day"]) == r["period"]]
    if args.json:
        print(json.dumps({"filters": filters_of(args), "group_by": args.group_by, "rows": rows, "marks": marks},
                         ensure_ascii=False))
        return 0
    print(f"✿ insights · tendencia por {'semana (lunes)' if week else 'día'} · {describe(filters_of(args))}")
    print(table(["período", "eventos", "tokens", "costo ≈ API", "sin tarifa"],
                [[r["period"] + (" ◆" if r["marks"] else ""), n(r["events"]), n(r["tokens"]), usd(r["cost_usd"]),
                  n(r["unpriced_tokens"])] for r in rows]))
    if marks:
        print("marcas:")
        for m in marks:
            print(f"  ◆ {m['day']}  {m['ref']}  {m['note']}")
    return 0


# session: una fila por (sesión, proyecto) con su rol; los eventos sin sesión (el backfill) juntos como «(sin sesión)»
SEP = "\x1f"   # el separador de la clave: un nombre de proyecto puede llevar «|»
SESSION_KEY = f"COALESCE(e.session_id, '') || char(31) || COALESCE(e.project, '') || char(31) || COALESCE(l.role, '')"
KEYS = {"model": "e.model", "provider": "e.provider", "role": "l.role", "project": "e.project", "session": SESSION_KEY}
MISSING = {"model": UNKNOWN, "provider": UNKNOWN, "role": UNATTRIBUTED, "project": UNKNOWN, "session": UNKNOWN}
NO_SESSION = "(sin sesión)"


def cmd_breakdown(conn, args):
    grouped = fold(aggregate(conn, args, KEYS[args.by]), lambda k, d: k if k is not None else MISSING[args.by])
    total = sum(t.tokens for t in grouped.values())
    rows = []
    for label in sorted(grouped, key=lambda k: (-grouped[k].tokens, k)):
        r = _row(label, grouped[label])
        if args.by == "session":
            sid, project, role = label.split(SEP)
            r.update(key=sid or NO_SESSION, project=project or UNKNOWN, role=role or UNATTRIBUTED)
        r["share_pct"] = round(100 * r["tokens"] / total, 1) if total else None
        rows.append(r)
    if args.json:
        print(json.dumps({"filters": filters_of(args), "by": args.by, "rows": rows}, ensure_ascii=False))
        return 0
    print(f"✿ insights · por {args.by} · {describe(filters_of(args))}")
    print(table([args.by, "eventos", "tokens", "%", "costo ≈ API", "sin tarifa"],
                [[r["key"], n(r["events"]), n(r["tokens"]), "—" if r["share_pct"] is None else f"{r['share_pct']:.1f}".replace(".", ","),
                  usd(r["cost_usd"]), n(r["unpriced_tokens"])] for r in rows]))
    return 0


def cmd_export(conn, args):
    if args.table and args.format != "csv":
        Parser().error("--table solo va con --format csv (json trae todas las tablas)")
    w, params = where(args)
    cols = ", ".join(f"e.{c}" for c in S.COLUMNS)
    events = conn.execute(f"SELECT {cols} {JOIN}{w} ORDER BY e.occurred_at, e.event_id", params).fetchall()
    sessions = {e[S.COLUMNS.index("session_id")] for e in events}
    links = conn.execute(f"SELECT {', '.join(LINK_COLUMNS)} FROM attribution_links ORDER BY id").fetchall()
    if filters_of(args):   # con filtros, solo los vínculos de las sesiones exportadas (con todo su historial)
        links = [r for r in links if r[1] in sessions]
    marks = conn.execute(f"SELECT {', '.join(MARK_COLUMNS)} FROM insight_marks ORDER BY id").fetchall()
    prs = conn.execute(f"SELECT {', '.join(PR_COLUMNS)} FROM pr_outcomes ORDER BY project, pr").fetchall()
    if args.format == "json":
        prices_ = conn.execute(f"SELECT {', '.join(PRICE_COLUMNS)} FROM model_prices ORDER BY model, category, valid_from").fetchall()
        print(json.dumps({"events": [dict(zip(S.COLUMNS, e)) for e in events],
                          "attribution_links": [dict(zip(LINK_COLUMNS, r)) for r in links],
                          "marks": [dict(zip(MARK_COLUMNS, r)) for r in marks],
                          "pr_outcomes": [dict(zip(PR_COLUMNS, r)) for r in prs],
                          "model_prices": [dict(zip(PRICE_COLUMNS, r)) for r in prices_]}, ensure_ascii=False))
        return 0
    header, rows = {"links": (LINK_COLUMNS, links), "marks": (MARK_COLUMNS, marks),
                    "pr_outcomes": (PR_COLUMNS, prs)}.get(args.table, (S.COLUMNS, events))
    w = csv.writer(sys.stdout, lineterminator="\n")
    w.writerow(header)
    for r in rows:
        w.writerow(["" if v is None else v for v in r])
    return 0


def _present(path, pattern=None):
    """¿Hay algún archivo (que cumpla el patrón de nombre, si se da) bajo path? Corta en el primero."""
    for root, _dirs, files in os.walk(path):
        if any(pattern is None or f.endswith(pattern) for f in files):
            return True
    return False


def harness_in_use(h):
    home = os.path.expanduser("~")
    if h == "claude-code":
        return _present(os.path.join(home, ".claude", "projects"), ".jsonl")
    if h == "codex":
        return _present(os.path.join(os.environ.get("CODEX_HOME") or os.path.join(home, ".codex"), "sessions"), ".jsonl")
    if h == "gemini":
        return bool(glob.glob(os.path.join(home, ".gemini", "tmp", "*", "chats", "*")))
    return False


MARKERS = (b'"session_meta"', b'"token_count"')
SCAN_LINES = 5000   # cuánto de la cabeza de un rollout se mira para encontrar su primer token_count


def fork_start(path):
    """Si el rollout es un fork cuyo primer token_count arranca con un acumulado mayor que su primera llamada
    (decisión 9 del ADR): {session_id, parent, first_total, first_call}; None en cualquier otro caso."""
    parent = sid = None
    try:
        with open(path, "rb") as f:
            for _ in range(SCAN_LINES):
                raw = f.readline(1 << 20)
                if not raw:
                    break
                if not raw.endswith(b"\n") and len(raw) == 1 << 20:   # una línea enorme: se descarta hasta su salto
                    while raw and not raw.endswith(b"\n"):
                        raw = f.readline(1 << 20)
                    continue
                if not any(m in raw for m in MARKERS):
                    continue
                try:
                    e = json.loads(raw)
                except ValueError:
                    continue
                p = e.get("payload") if isinstance(e, dict) else None
                if not isinstance(p, dict):
                    continue
                if sid is None and e.get("type") != "session_meta":
                    return None   # sin session_meta al principio no se sabe de quién es ni si es un fork
                if e.get("type") == "session_meta" and sid is None:
                    sid = p.get("session_id") or p.get("id")
                    parent = p.get("forked_from_id") or p.get("parent_thread_id")
                    if not parent:
                        return None   # no es un fork: no hace falta leer más
                elif e.get("type") == "event_msg" and p.get("type") == "token_count" and isinstance(p.get("info"), dict):
                    tot, last = p["info"].get("total_token_usage"), p["info"].get("last_token_usage")
                    if not (isinstance(tot, dict) and isinstance(last, dict)):
                        continue
                    first_total = (S._int(tot.get("input_tokens")) or 0) + (S._int(tot.get("output_tokens")) or 0)
                    first_call = (S._int(last.get("input_tokens")) or 0) + (S._int(last.get("output_tokens")) or 0)
                    if first_total > first_call:
                        return {"session_id": sid, "parent": parent, "first_total": first_total, "first_call": first_call,
                                "path": path}
                    return None
    except OSError:
        return None
    return None


def cmd_doctor(conn, args):
    one = lambda sql: conn.execute(sql).fetchall()   # noqa: E731
    sources = [{"source": s, "events": c, "first": a, "last": b} for s, c, a, b in
               one("SELECT source, COUNT(*), MIN(occurred_at), MAX(occurred_at) FROM usage_events GROUP BY source ORDER BY source")]
    counts = dict(one("SELECT harness, COUNT(*) FROM usage_events GROUP BY harness"))
    harnesses = []
    for h in list(HARNESSES) + sorted(set(counts) - set(HARNESSES)):
        in_use, events = harness_in_use(h), counts.get(h, 0)
        status = "ok"
        if in_use and h not in INGESTED and h in HARNESSES:
            status = "sin-ingesta"
        elif in_use and not events:
            status = "sin-eventos"
        harnesses.append({"harness": h, "in_use": in_use, "events": events, "status": status})
    errors = [{"path": p, "errors": e} for p, e in
              one("SELECT path, errors FROM ingestion_sources WHERE errors > 0 ORDER BY path")]
    recon = [{"session_id": s, "status": st, "events_tokens": a, "reported_tokens": b, "note": nt, "path": p} for
             s, st, a, b, nt, p in one("SELECT session_id, status, events_tokens, reported_tokens, note, path "
                                       "FROM codex_reconciliation WHERE status <> 'ok' ORDER BY session_id")]
    # un modelo sin tarifa en algún día: sus eventos y tokens en los grupos (día, modelo) que quedaron N/D
    bad = {}
    for bucket, model, _k, _a, _q, cnt, i, o, cr, cw, _cw1h in aggregate(conn, args):
        day = local_day_of(bucket)
        if not (day and model and prices.rates_for(model, day)):
            e = bad.setdefault(model or UNKNOWN, [0, 0])
            e[0] += cnt
            e[1] += i + o + cr + cw
    unpriced = [{"model": m, "events": v[0], "tokens": v[1]} for m, v in sorted(bad.items(), key=lambda kv: (-kv[1][1], kv[0]))]
    nolink = conn.execute("SELECT COUNT(DISTINCT e.session_id) " + JOIN +
                          " WHERE e.session_id IS NOT NULL AND l.id IS NULL").fetchone()[0]
    forks = [f for f in (fork_start(p) for (p,) in one("SELECT path FROM codex_reconciliation ORDER BY path")) if f]
    res = {"sources": sources, "harnesses": harnesses, "source_errors": errors, "codex_reconciliation": recon,
           "unpriced_models": unpriced, "sessions_without_link": nolink, "forks": forks,
           "prs_in_store": conn.execute("SELECT COUNT(*) FROM pr_outcomes").fetchone()[0]}
    if args.json:
        print(json.dumps(res, ensure_ascii=False))
        return 0
    print("✿ insights doctor")
    print("fuentes:" + ("" if sources else " ninguna (el store está vacío: bk insights ingest)"))
    for s in sources:
        print(f"  {s['source']}: {n(s['events'])} eventos, de {str(s['first'])[:10]} a {str(s['last'])[:10]}")
    print("harnesses:")
    for h in harnesses:
        note = {"ok": "", "sin-ingesta": " — en uso y sin ingesta: su consumo no entra al store",
                "sin-eventos": " — hay archivos y no entró ningún evento: bk insights ingest"}[h["status"]]
        print(f"  {h['harness']}: {n(h['events'])} eventos{' (en uso)' if h['in_use'] else ''}{note}")
    print(f"errores de ingesta: {len(errors)}" + "".join(f"\n  {e['path']}: {e['errors']} líneas rotas" for e in errors))
    print(f"conciliaciones de Codex que no cierran: {len(recon)}"
          + "".join(f"\n  {r['session_id']}: {r['status']}" + (f" ({r['note']})" if r["note"] else "") for r in recon))
    print(f"modelos sin tarifa (N/D): {len(unpriced)}"
          + "".join(f"\n  {u['model']}: {n(u['events'])} eventos, {n(u['tokens'])} tokens" for u in unpriced))
    print(f"sesiones sin vínculo de atribución: {n(nolink)}" + (" (bk insights attribute)" if nolink else ""))
    print(f"forks que arrancan con el acumulado del padre: {len(forks)}"
          + "".join(f"\n  {f['session_id']} (de {f['parent']}): acumulado {n(f['first_total'])} contra una llamada de {n(f['first_call'])}"
                    for f in forks))
    return 0


def cmd_efficiency(conn, args):
    import insights_efficiency   # acá y no arriba: él usa las funciones de este módulo (se las pasa)
    return insights_efficiency.run(conn, args, sys.modules[__name__])


# ---------- marcas ----------

HEX_REF = re.compile(r"[0-9a-fA-F]{7,40}")
ADR_REF = re.compile(r"ADR-\d+", re.I)


def commit_day(ref):
    """El día local del commit `ref` en el repo de la carpeta actual; None si no es un commit que git conozca."""
    if ref.startswith("-"):   # un ref nunca es una opción de git (--output=archivo trunca un archivo)
        return None
    try:
        r = subprocess.run(["git", "log", "-1", "--format=%cI", "--end-of-options", ref, "--"], capture_output=True, text=True, timeout=5)
        if r.returncode:
            return None
        return datetime.fromisoformat(r.stdout.strip()).astimezone().date()
    except (OSError, ValueError, subprocess.SubprocessError):
        return None


def cmd_mark(conn, args):
    ref, note = args.ref.strip(), args.note.strip()
    if not ref or len(ref) > MAX_REF or any(ord(c) < 32 for c in ref):
        Parser().error(f"la referencia va de 1 a {MAX_REF} caracteres, sin saltos de línea")
    if not note or len(note) > MAX_NOTE:
        Parser().error(f"la nota va de 1 a {MAX_NOTE} caracteres")
    cols = ", ".join(MARK_COLUMNS)
    row = conn.execute(f"SELECT {cols} FROM insight_marks WHERE ref = ? AND note = ?", (ref, note)).fetchone()
    created = updated = False
    if row is None:
        kind = args.kind or ("commit" if HEX_REF.fullmatch(ref) else "adr" if ADR_REF.match(ref) else "other")
        day = args.at
        if day is None and kind == "commit":
            day = commit_day(ref)
            if day is None:   # un hash que git no conoce acá: la fecha de hoy sería inventada
                Parser().error(f"git no conoce el commit «{ref}» en esta carpeta: pasá --at AAAA-MM-DD")
        conn.execute("INSERT INTO insight_marks (ref, kind, note, day, created_at) VALUES (?, ?, ?, ?, ?)",
                     (ref, kind, note, (day or date.today()).isoformat(), S._now()))
        created = True
    else:   # repetirla con otro --at o --kind la corrige (el día mal puesto no se queda para siempre)
        day = args.at.isoformat() if args.at else row[4]
        kind = args.kind or row[2]
        if (day, kind) != (row[4], row[2]):
            conn.execute("UPDATE insight_marks SET day = ?, kind = ? WHERE id = ?", (day, kind, row[0]))
            updated = True
    conn.commit()
    mark = dict(zip(MARK_COLUMNS, conn.execute(f"SELECT {cols} FROM insight_marks WHERE ref = ? AND note = ?", (ref, note)).fetchone()))
    if args.json:
        print(json.dumps({"mark": mark, "created": created, "updated": updated}, ensure_ascii=False))
    else:
        print(f"✿ insights: marca #{mark['id']} {mark['ref']} ({mark['kind']}, {mark['day']}): {mark['note']}"
              + ("" if created else " — actualizada" if updated else " — ya estaba"))
    return 0


def cmd_marks(conn, args):
    marks = marks_between(conn)
    if args.json:
        print(json.dumps({"marks": marks}, ensure_ascii=False))
        return 0
    print("✿ insights · marcas" + ("" if marks else ": ninguna (bk insights mark <ref> \"<nota>\")"))
    for m in marks:
        print(f"  #{m['id']}  {m['day']}  {m['kind']}  {m['ref']}  {m['note']}")
    return 0


# ---------- comparar períodos ----------

def base_project(project):
    """El proyecto sin el sufijo de worktree: `repo#110` es del proyecto `repo`."""
    return None if project is None else project.split("#")[0]


def merge_day(ts):
    try:
        t = datetime.fromisoformat(str(ts).replace("Z", "+00:00"))
    except ValueError:
        return None
    return (t if t.tzinfo else t.replace(tzinfo=timezone.utc)).astimezone().date().isoformat()


def percentile(values, p):
    """Rango más cercano: el valor en la posición ceil(p·n) de los ordenados."""
    v = sorted(values)
    return v[max(math.ceil(p / 100 * len(v)), 1) - 1] if v else None


def pr_unit_key(project, issue, pr):
    """La unidad de trabajo de un PR (ADR-004 decisión 5): el issue que cierra, con todos sus PRs; sin issue, el PR solo.
    La usan compare y efficiency, así cuentan la misma unidad."""
    return (project, "issue", issue) if issue is not None else (project, "pr", pr)


def build_units(conn):
    """Las unidades de trabajo: un issue con todos sus PRs (o el PR suelto si no cierra un issue). Una unidad cuenta cuando
    tiene algún PR mergeado y su día es el del último merge. Devuelve ({unidad: {prs, merged: [días]}}, {sesión: unidad})."""
    units, pr_unit = {}, {}
    for project, pr, issue, state, merged_at in conn.execute("SELECT project, pr, issue, state, merged_at FROM pr_outcomes"):
        key = pr_unit_key(project, issue, pr)
        pr_unit[(project, pr)] = key
        u = units.setdefault(key, {"project": project, "merged": []})
        day = merge_day(merged_at) if state == "merged" else None
        if day:
            u["merged"].append(day)
    session_unit = {}
    for sid, project, issue, pr in conn.execute("SELECT session_id, project, issue, pr FROM attribution_links WHERE superseded_at IS NULL"):
        bp = base_project(project)
        key = pr_unit.get((bp, pr)) if pr is not None else None
        if key is None and issue is not None and (bp, "issue", issue) in units:
            key = (bp, "issue", issue)
        if key is not None:
            session_unit[sid] = key
    return units, session_unit


def mix(rows):
    total = sum(t for _k, t in rows)
    return [{"key": k, "tokens": t, "share_pct": round(100 * t / total, 1) if total else None}
            for k, t in sorted(rows, key=lambda kt: (-kt[1], kt[0]))]


def period_stats(conn, args, lo, hi, units, unit_totals):
    bp = base_project(args.project)
    in_project = lambda project: bp is None or base_project(project) == bp   # noqa: E731
    lo_s, hi_s = lo.isoformat(), hi.isoformat()
    merged_prs = 0
    for project, state, merged_at in conn.execute("SELECT project, state, merged_at FROM pr_outcomes"):
        d = merge_day(merged_at) if state == "merged" else None
        if d and lo_s <= d <= hi_s and in_project(project):
            merged_prs += 1
    tokens, costs, unpriced_units = [], [], 0
    for key, u in units.items():
        t = unit_totals.get(key)
        if not (u["merged"] and in_project(u["project"]) and t and t.events and lo_s <= max(u["merged"]) <= hi_s):
            continue
        tokens.append(t.tokens)
        if t.unpriced:
            unpriced_units += 1
        else:
            costs.append(t.cost)
    count = len(tokens)
    enough = count >= MIN_N
    cost_enough = len(costs) >= MIN_N   # los percentiles de costo salen de las unidades con tarifa, y se cuentan ellas
    # los eventos del período (por su día local), con las mismas dimensiones: cobertura y mezcla de modelos y roles
    pargs = argparse.Namespace(since=lo, until=hi, project=None, provider=args.provider, model=args.model, role=args.role)
    rows = [r for r in aggregate(conn, pargs, "COALESCE(l.role, '') || char(31) || COALESCE(e.project, '')")
            if in_project(r[2].split("\x1f", 1)[1] or None)]
    cov = fold(rows, lambda k, d: "").get("") or Totals()
    total = cov.tokens
    roles = fold(rows, lambda k, d: k.split("\x1f", 1)[0] or UNATTRIBUTED)
    models = {}
    for _b, model, _k, _a, _q, _n, i, o, cr, cw, _cw1h in rows:
        models[model or UNKNOWN] = models.get(model or UNKNOWN, 0) + i + o + cr + cw
    return {
        "range": {"from": lo_s, "to": hi_s}, "merged_prs": merged_prs, "n": count, "sufficient": enough,
        "tokens_total": sum(tokens), "tokens_p50": percentile(tokens, 50) if enough else None,
        "tokens_p90": percentile(tokens, 90) if enough else None,
        "cost_usd_total": sum(costs) if costs or not count else None, "cost_usd_total_partial": unpriced_units > 0,
        "cost_usd_p50": percentile(costs, 50) if cost_enough else None,
        "cost_usd_p90": percentile(costs, 90) if cost_enough else None,
        "cost_priced_units": len(costs), "cost_unpriced_units": unpriced_units,
        "coverage": {"attributed_tokens": cov.attributed, "unattributed_tokens": total - cov.attributed,
                     "attributed_pct": round(100 * cov.attributed / total, 1) if total else None},
        "models": mix(list(models.items())), "roles": mix([(k, t.tokens) for k, t in roles.items()]),
    }


def resolve_around(conn, ref, window):
    ref = ref.strip()
    rows = conn.execute(f"SELECT {', '.join(MARK_COLUMNS)} FROM insight_marks WHERE ref = ? OR id = ? ORDER BY id",
                        (ref, int(ref) if ref.isdigit() else -1)).fetchall()
    marks = [dict(zip(MARK_COLUMNS, r)) for r in rows]
    if not marks:
        Parser().error(f"no hay una marca «{ref}» (bk insights marks las lista)")
    if len(marks) > 1:
        Parser().error(f"«{ref}» es ambigua: " + ", ".join(f"#{m['id']} ({m['note']})" for m in marks) + "; usá el número")
    day = date.fromisoformat(marks[0]["day"])
    return marks[0], (day - timedelta(days=window), day - timedelta(days=1)), (day, day + timedelta(days=window - 1))


def pct(a, b):
    return None if a is None or not b else round(100 * (a - b) / b, 1)


def sample_hint(conn, args):
    """Por qué no hay muestra cuando el store no tiene PRs, o ninguno es del proyecto pedido; None si hay PRs que mirar."""
    projects = sorted({base_project(r[0]) for r in conn.execute("SELECT project FROM pr_outcomes")})
    if not projects:
        return "pr_outcomes está vacío: no hay PRs mergeados en el store; traelos con --refresh [--repo OWNER/REPO] (bk insights compare o efficiency)"
    bp = base_project(args.project)
    if bp is not None and bp not in projects:
        return (f"ningún PR coincide con --project {bp}: el store tiene PRs de {', '.join(projects)}; "
                "revisá --project o corré --refresh --project con ese nombre")
    return None


def period_warnings(before, after):
    out = []
    ln = lambda r: (r[1] - r[0]).days + 1   # noqa: E731
    if ln(before) != ln(after):
        out.append(f"los períodos tienen distinto largo ({ln(before)} y {ln(after)} días): los totales no son comparables; los p50 por PR sí")
    if after[1] > date.today():
        out.append(f"el «después» llega al futuro (hasta {after[1].isoformat()}): todavía no terminó, los totales no son comparables; los p50 por PR sí")
    return out


def cmd_compare(conn, args):
    if args.repo:
        args.project = resolve_repo_project(conn, args)
    if args.around:
        mark, before, after = resolve_around(conn, args.around, args.window or DEFAULT_WINDOW)
    else:
        mark, before, after = None, args.before, args.after
    units, session_unit = build_units(conn)
    dargs = argparse.Namespace(since=None, until=None, project=None, provider=args.provider, model=args.model, role=args.role)
    unit_totals = fold(aggregate(conn, dargs, "e.session_id"), lambda k, d: session_unit.get(k))
    sides = [period_stats(conn, args, lo, hi, units, unit_totals) for lo, hi in (before, after)]
    old, new = sides
    ok = old["sufficient"] and new["sufficient"]
    hint = sample_hint(conn, args) if not ok else None
    res = {"filters": filters_of(args), "mark": mark, "min_n": MIN_N, "before": old, "after": new, "sufficient": ok,
           "change_pct": {"tokens_p50": pct(new["tokens_p50"], old["tokens_p50"]),
                          "cost_usd_p50": pct(new["cost_usd_p50"], old["cost_usd_p50"])} if ok else None,
           "message": None if ok else f"muestra insuficiente: n antes {old['n']}, n después {new['n']} (hacen falta {MIN_N} de cada lado)",
           "hint": hint,
           "warnings": period_warnings(before, after), "notice": NOTICE}
    if args.json:
        print(json.dumps(res, ensure_ascii=False))
        return 0
    num = lambda x: "—" if x is None else n(x)   # noqa: E731
    head = f"✿ insights compare · antes {old['range']['from']}..{old['range']['to']} · después {new['range']['from']}..{new['range']['to']}"
    print(head + (f" · {describe(res['filters'])}" if res["filters"] else ""))
    if mark:
        print(f"marca #{mark['id']} {mark['ref']} ({mark['kind']}, {mark['day']}): {mark['note']}")
    pc = lambda x: "—" if x is None else f"{x:.1f} %".replace(".", ",")   # noqa: E731
    # «—» es muestra insuficiente; N/D es que hay muestra de tokens pero faltan unidades con tarifa para el percentil de costo
    cost_pct = lambda s_, k: usd(s_[k]) if s_[k] is not None else ("N/D" if s_["sufficient"] else "—")   # noqa: E731
    total_cost = lambda s_: (f"≥ {usd(s_['cost_usd_total'])} (parcial)" if s_["cost_usd_total_partial"] and s_["cost_usd_total"] is not None   # noqa: E731
                             else "N/D (parcial)" if s_["cost_usd_total_partial"] else usd(s_["cost_usd_total"]))
    rows = [["PRs mergeados", n(old["merged_prs"]), n(new["merged_prs"])],
            ["n (con tokens atribuidos)", n(old["n"]), n(new["n"])],
            ["tokens totales", n(old["tokens_total"]), n(new["tokens_total"])],
            ["tokens p50 por PR", num(old["tokens_p50"]), num(new["tokens_p50"])],
            ["tokens p90 por PR", num(old["tokens_p90"]), num(new["tokens_p90"])],
            ["costo ≈ API total", total_cost(old), total_cost(new)],
            ["costo p50 por PR", cost_pct(old, "cost_usd_p50"), cost_pct(new, "cost_usd_p50")],
            ["costo p90 por PR", cost_pct(old, "cost_usd_p90"), cost_pct(new, "cost_usd_p90")],
            ["cobertura atribuida", pc(old["coverage"]["attributed_pct"]), pc(new["coverage"]["attributed_pct"])]]
    print(table(["", "antes", "después"], rows))
    for s_, name in ((old, "antes"), (new, "después")):
        if s_["cost_unpriced_units"]:
            print(f"  {name}: {s_['cost_unpriced_units']} PRs con tokens sin tarifa (costo N/D en ellos, fuera del total y de los percentiles de costo; "
                  f"los percentiles salen de los {s_['cost_priced_units']} con tarifa y piden {MIN_N})")
    if ok:
        c = res["change_pct"]
        fmt = lambda x: "N/D" if x is None else f"{x:+.1f} %".replace(".", ",")   # noqa: E731
        print(f"cambio p50 por PR: tokens {fmt(c['tokens_p50'])} · costo {fmt(c['cost_usd_p50'])}")
    else:
        print(res["message"] + ": no se da un porcentaje")
        if hint:
            print(f"por qué: {hint}")
    for w in res["warnings"]:
        print(f"aviso: {w}")
    for key, label in (("models", "modelos"), ("roles", "roles")):
        for s_, name in ((old, "antes"), (new, "después")):
            print(f"mezcla de {label} {name}: " + (" · ".join(f"{m['key']} {pc(m['share_pct'])}" for m in s_[key]) or "sin eventos"))
    print(NOTICE)
    return 0


def slug_for_project(name, memo):
    """owner/repo de GitHub del proyecto `name` (la carpeta ~/<name> o un workspace de Orca); None si no se encuentra."""
    import metrics
    if name not in memo:
        paths = [os.path.expanduser(f"~/{name}")] + glob.glob(os.path.expanduser(f"~/orca/workspaces/*/{name}"))
        memo[name] = next((s_ for s_ in (metrics.slug_of(p, {}) for p in paths if os.path.isdir(p)) if s_), None)
    return memo[name]


def repo_match(project, repo, memo):
    """--repo R: el proyecto es del repo R (el nombre del repo de GitHub, su OWNER/REPO o el nombre de la carpeta del proyecto)."""
    bp = base_project(project)
    if bp in (None, "", "?"):
        return False
    if bp == repo:
        return True
    slug = slug_for_project(bp, memo)
    if slug is None:   # sin carpeta local: un OWNER/REPO se guarda como el proyecto REPO (lo mismo que hace --refresh)
        return "/" in repo and bp == repo.split("/")[-1]
    return repo in (slug, slug.split("/")[1])


def store_projects(conn):
    """Los proyectos (sin sufijo de worktree) que el store conoce, por su consumo o por sus PRs."""
    found = set()
    for table in ("usage_events", "pr_outcomes"):
        found |= {base_project(r[0]) for r in conn.execute(f"SELECT DISTINCT project FROM {table}")}
    return sorted(p for p in found if p not in (None, "", "?"))


def resolve_repo_project(conn, args):
    """El proyecto que pide --repo: el único del store que es de ese repo; si ninguno, el nombre del repo (no trae nada)."""
    memo = {}
    found = [p for p in store_projects(conn) if repo_match(p, args.repo, memo)]
    if len(found) > 1:
        Parser().error(f"--repo {args.repo} es ambiguo: lo son los proyectos {', '.join(found)}; usá --project")
    project = found[0] if found else args.repo.split("/")[-1]
    if args.project and args.refresh:
        return base_project(args.project)
    if args.project and base_project(args.project) != project and not args.refresh:   # con --refresh, --project es el nombre con que se guardan los PRs de --repo
        Parser().error(f"--repo {args.repo} (el proyecto {project}) y --project {args.project} piden proyectos distintos")
    return project


def refresh_targets(conn, args):
    """[(proyecto, owner/repo)] que trae --refresh: el de --repo; sin él, los proyectos del store (o --project) con su repo
    de GitHub, y si ninguno tiene, el de esta carpeta."""
    import metrics
    memo = {}
    if args.repo:
        slug = args.repo if "/" in args.repo else slug_for_project(args.repo, memo)
        if not slug:
            Parser().error(f"--refresh no encuentra el repo de «{args.repo}» en esta máquina: usá --repo OWNER/REPO")
        project = base_project(args.project) or next((p for p in store_projects(conn) if repo_match(p, slug, memo)), slug.split("/")[-1])
        return [(project, slug)]
    names = [base_project(args.project)] if args.project else store_projects(conn)
    targets = [(p, slug_for_project(p, memo)) for p in names]
    targets = [(p, slug) for p, slug in targets if slug]
    if not targets:
        slug = metrics.slug_of(os.getcwd(), {})
        if not slug:
            Parser().error("--refresh necesita --repo OWNER/REPO (esta carpeta no tiene un remoto de GitHub)")
        targets = [(base_project(args.project) or slug.split("/")[-1], slug)]
    return targets


def refresh_prs(conn, args):
    """Trae de gh los PRs (mergeados, cerrados sin merge y abiertos) de cada repo y los guarda en pr_outcomes con su título,
    sus reviews y los bloqueantes de cada una. Si gh falla en un repo, avisa y sigue con lo que ya está en el store."""
    import metrics
    from deviations import review_blockers
    for project, repo in refresh_targets(conn, args):
        try:
            r = subprocess.run(["gh", "pr", "list", "--repo", repo, "--state", "all", "--limit", "1000",
                                "--json", "number,title,state,createdAt,mergedAt,closingIssuesReferences,headRefName,reviews"],
                               capture_output=True, text=True, timeout=120)
            if r.returncode:
                raise RuntimeError(f"gh salió con {r.returncode}")
            raw = json.loads(r.stdout or "[]")
            if len(raw) >= 1000:
                print(f"bk insights: gh devolvió el límite de 1000 PRs de {repo}: puede faltar historia en el período más viejo", file=sys.stderr)
            rows = []
            for p in raw:
                state = {"MERGED": "merged", "CLOSED": "closed", "OPEN": "open"}.get(p.get("state"))
                if not state or (state == "merged" and not p.get("mergedAt")):
                    continue
                refs = [i["number"] for i in p.get("closingIssuesReferences") or [] if isinstance(i, dict) and isinstance(i.get("number"), int)]
                if not refs:   # sin Closes #N: el issue es el N de su rama (claude/N-…, feat/N-…), así compare y efficiency leen la misma unidad
                    m = metrics.BRANCH.match(str(p.get("headRefName") or ""))
                    refs = [int(m.group(1))] if m else []
                # una entrada por review publicada (ronda), en orden; null = el cuerpo no habla de bloqueantes
                reviews = [x for x in p.get("reviews") or [] if x.get("state") != "PENDING"]
                rows.append((project, int(p["number"]), refs[0] if refs else None, state,
                             p.get("mergedAt") if state == "merged" else None, S._now(),
                             str(p.get("title") or ""), p.get("createdAt"), len(reviews),
                             json.dumps([review_blockers(x.get("body")) for x in reviews])))
        except (OSError, ValueError, KeyError, TypeError, AttributeError, RuntimeError, subprocess.SubprocessError) as ex:
            print(f"bk insights: no pude traer los PRs de {repo} de gh ({ex}): consulto lo que ya está en el store", file=sys.stderr)
            continue
        with conn:
            conn.executemany("INSERT INTO pr_outcomes (project, pr, issue, state, merged_at, fetched_at, title, created_at, reviews, blockers) "
                             "VALUES (?, ?, ?, ?, ?, ?, ?, ?, ?, ?) "
                             "ON CONFLICT(project, pr) DO UPDATE SET issue = excluded.issue, state = excluded.state, "
                             "merged_at = excluded.merged_at, fetched_at = excluded.fetched_at, title = excluded.title, "
                             "created_at = excluded.created_at, reviews = excluded.reviews, blockers = excluded.blockers", rows)


def load_export(conn, path):
    """Carga un `export --format json` en un store vacío para consultarlo."""
    with open(path, encoding="utf-8") as f:
        data = json.load(f)
    if not isinstance(data, dict):
        raise ValueError("no es un export de bk insights")
    tables = (("usage_events", S.COLUMNS, "events"), ("attribution_links", LINK_COLUMNS, "attribution_links"),
              ("insight_marks", MARK_COLUMNS, "marks"), ("pr_outcomes", PR_COLUMNS, "pr_outcomes"),
              ("model_prices", PRICE_COLUMNS, "model_prices"))
    with conn:
        for table, cols, key in tables:
            rows = data.get(key, [])
            if not isinstance(rows, list):
                raise ValueError(f"«{key}» no es una lista")
            verb = "INSERT OR REPLACE" if table == "model_prices" else "INSERT OR IGNORE"   # el precio del export gana a la semilla
            conn.executemany(f"{verb} INTO {table} ({', '.join(cols)}) VALUES ({', '.join('?' * len(cols))})",
                             [tuple(r.get(c) if table == "pr_outcomes" else r[c] for c in cols) for r in rows])   # un export de antes de la migración 7 no trae las columnas nuevas de los PRs


def compare_from_export(args):
    """compare sobre un export, en un store temporal: no toca el store real, y los precios salen del export."""
    saved = os.environ.get("XDG_STATE_HOME")
    with tempfile.TemporaryDirectory() as tmp:
        os.environ["XDG_STATE_HOME"] = tmp
        try:
            conn = S.connect()
            try:
                load_export(conn, args.from_export)
                return cmd_compare(conn, args)
            finally:
                conn.close()
        except (OSError, ValueError, KeyError, TypeError, sqlite3.Error) as ex:
            print(f"bk insights: no pude leer el export «{args.from_export}» ({ex.__class__.__name__}: {ex})", file=sys.stderr)
            return 1
        finally:
            if saved is None:
                os.environ.pop("XDG_STATE_HOME", None)
            else:
                os.environ["XDG_STATE_HOME"] = saved


COMMANDS = {"summary": cmd_summary, "trend": cmd_trend, "breakdown": cmd_breakdown, "export": cmd_export,
            "doctor": cmd_doctor, "efficiency": cmd_efficiency, "mark": cmd_mark, "marks": cmd_marks, "compare": cmd_compare}


def check_compare(args):
    if args.around:
        if args.before or args.after:
            Parser().error("--around no se mezcla con --before ni --after")
    elif not (args.before and args.after):
        Parser().error("compare necesita --before y --after (o --around <marca>)")
    if args.window is not None and not (args.around and 1 <= args.window <= 366):
        Parser().error("--window va de 1 a 366 días y solo con --around")
    if args.before and args.after and args.before[1] >= args.after[0]:
        Parser().error("--before tiene que terminar antes de que empiece --after (los períodos no se solapan ni se invierten)")
    if args.refresh and args.from_export:
        Parser().error("--refresh no se mezcla con --from-export (un export no vuelve a preguntarle a gh)")


def main(argv):
    if argv[:1] in (["ingest"], ["attribute"]):
        return S.main(argv)
    if not argv or argv[0] in ("-h", "--help", "help"):
        print(USAGE)
        return 0
    if "-h" in argv or "--help" in argv:   # también después del subcomando
        print(USAGE)
        return 0
    args = build_parser().parse_args(argv)
    if args.cmd not in ("doctor", "mark", "marks", "compare") and args.since and args.until and args.since > args.until:
        Parser().error("--since es posterior a --until")
    if args.cmd in ("compare", "efficiency") and args.repo is not None and (args.repo.startswith("-") or not args.repo):
        Parser().error("--repo es el nombre de un repo (o OWNER/REPO) y no empieza con «-»")   # llega a `gh --repo`: nunca una opción
    if args.cmd == "compare":
        check_compare(args)
        if args.from_export:
            return compare_from_export(args)
    if args.cmd in ("mark", "marks"):
        args.no_ingest = True   # una marca no necesita el consumo nuevo
    ingest_first(args)
    conn = S.connect()
    if args.cmd in ("compare", "efficiency") and args.refresh:
        refresh_prs(conn, args)
    try:
        return COMMANDS[args.cmd](conn, args)
    finally:
        conn.close()


if __name__ == "__main__":
    sys.exit(main(sys.argv[1:]))
