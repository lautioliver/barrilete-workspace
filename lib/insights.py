#!/usr/bin/env python3
"""Consultas de BK Insights sobre el store (ADR-004, #127): la capa de consulta de `bk insights`.

    bk insights summary                       tokens, costo ≈ API y cobertura del período
    bk insights trend --group-by day|week     lo mismo por día o semana (lunes), en hora local
    bk insights breakdown --by model|provider|role|project
    bk insights export --format json|csv      eventos y vínculos: es el backup de la decisión 3 del ADR
    bk insights doctor                        qué tan completo y sano está el store
    bk insights ingest | attribute            los de lib/insights_store.py

Filtros comunes (summary, trend, breakdown, export): --since y --until (AAAA-MM-DD, días locales, inclusivos),
--project, --provider, --model y --role (el rol sale del vínculo vigente de attribution_links; `sin-atribuir` es lo
que no tiene rol). Todos aceptan --json y --no-ingest.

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
import os
import sys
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

USAGE = """uso: bk insights <subcomando> [opciones]
  summary                                tokens, costo ≈ API y cobertura
  trend --group-by day|week              consumo por día o semana (lunes), en hora local
  breakdown --by model|provider|role|project
  export --format json|csv [--table events|links]   backup: eventos y vínculos (csv: una tabla por vez)
  efficiency --unit pr [--repo R] [--refresh]   (ingiere y atribuye antes) por PR mergeado: tokens, costo ≈ API, rondas, desvíos y lecciones (bk metrics es su alias)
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


def build_parser():
    common = Parser(add_help=False)
    common.add_argument("--json", action="store_true")
    common.add_argument("--no-ingest", action="store_true", dest="no_ingest")
    filt = Parser(add_help=False)
    filt.add_argument("--since", type=_day)
    filt.add_argument("--until", type=_day)
    for f in ("project", "provider", "model", "role"):
        filt.add_argument(f"--{f}")
    p = Parser(prog="bk insights", add_help=False)
    sub = p.add_subparsers(dest="cmd", required=True)
    sub.add_parser("summary", parents=[common, filt], add_help=False)
    t = sub.add_parser("trend", parents=[common, filt], add_help=False)
    t.add_argument("--group-by", choices=("day", "week"), default="day", dest="group_by")
    b = sub.add_parser("breakdown", parents=[common, filt], add_help=False)
    b.add_argument("--by", choices=("model", "provider", "role", "project"), required=True)
    x = sub.add_parser("export", parents=[common, filt], add_help=False)
    x.add_argument("--format", choices=("json", "csv"), default="json")
    x.add_argument("--table", choices=("events", "links"))
    sub.add_parser("doctor", parents=[common], add_help=False)
    e = sub.add_parser("efficiency", parents=[common, filt], add_help=False)
    e.add_argument("--unit", choices=("pr",), required=True)
    e.add_argument("--repo")
    e.add_argument("--refresh", action="store_true")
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


def cmd_trend(conn, args):
    week = args.group_by == "week"
    grouped = fold(aggregate(conn, args), lambda k, d: NO_DATE if d is None else (monday(d) if week else d))
    rows = [_row(p, grouped[p], "period") for p in sorted(grouped, key=lambda p: (p == NO_DATE, p))]
    if args.json:
        print(json.dumps({"filters": filters_of(args), "group_by": args.group_by, "rows": rows}, ensure_ascii=False))
        return 0
    print(f"✿ insights · tendencia por {'semana (lunes)' if week else 'día'} · {describe(filters_of(args))}")
    print(table(["período", "eventos", "tokens", "costo ≈ API", "sin tarifa"],
                [[r["period"], n(r["events"]), n(r["tokens"]), usd(r["cost_usd"]), n(r["unpriced_tokens"])] for r in rows]))
    return 0


KEYS = {"model": "e.model", "provider": "e.provider", "role": "l.role", "project": "e.project"}
MISSING = {"model": UNKNOWN, "provider": UNKNOWN, "role": UNATTRIBUTED, "project": UNKNOWN}


def cmd_breakdown(conn, args):
    grouped = fold(aggregate(conn, args, KEYS[args.by]), lambda k, d: k if k is not None else MISSING[args.by])
    total = sum(t.tokens for t in grouped.values())
    rows = []
    for label in sorted(grouped, key=lambda k: (-grouped[k].tokens, k)):
        r = _row(label, grouped[label])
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
        Parser().error("--table solo va con --format csv (json trae las dos tablas)")
    w, params = where(args)
    cols = ", ".join(f"e.{c}" for c in S.COLUMNS)
    events = conn.execute(f"SELECT {cols} {JOIN}{w} ORDER BY e.occurred_at, e.event_id", params).fetchall()
    sessions = {e[S.COLUMNS.index("session_id")] for e in events}
    links = conn.execute(f"SELECT {', '.join(LINK_COLUMNS)} FROM attribution_links ORDER BY id").fetchall()
    if filters_of(args):   # con filtros, solo los vínculos de las sesiones exportadas (con todo su historial)
        links = [r for r in links if r[1] in sessions]
    if args.format == "json":
        print(json.dumps({"events": [dict(zip(S.COLUMNS, e)) for e in events],
                          "attribution_links": [dict(zip(LINK_COLUMNS, r)) for r in links]}, ensure_ascii=False))
        return 0
    header, rows = (LINK_COLUMNS, links) if args.table == "links" else (S.COLUMNS, events)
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
           "unpriced_models": unpriced, "sessions_without_link": nolink, "forks": forks}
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


COMMANDS = {"summary": cmd_summary, "trend": cmd_trend, "breakdown": cmd_breakdown, "export": cmd_export,
            "doctor": cmd_doctor, "efficiency": cmd_efficiency}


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
    if args.cmd != "doctor" and args.since and args.until and args.since > args.until:
        Parser().error("--since es posterior a --until")
    ingest_first(args)
    conn = S.connect()
    try:
        return COMMANDS[args.cmd](conn, args)
    finally:
        conn.close()


if __name__ == "__main__":
    sys.exit(main(sys.argv[1:]))
