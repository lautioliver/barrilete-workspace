#!/usr/bin/env python3
"""Store local de BK Insights (ADR-004, #105): el consumo de Claude Code en SQLite.

El store es ${XDG_STATE_HOME:-~/.local/state}/bk/insights/usage.db (0600, carpeta 0700): solo metadatos
(contadores, ids, modelo, proyecto, tiempos), nunca el contenido de un mensaje. Claude Code borra sus
transcripts a los 30 días; lo que no entra acá se pierde.

    bk insights ingest [--json]    lee lo nuevo de ~/.claude/projects/**/*.jsonl (incluidos los subagentes)
                                   e importa la caché de `bk stats` como backfill. A pedido y antes de cada
                                   consulta de `bk insights`; idempotente, con lock. Nunca corre en un hook,
                                   ni en el pie de tmux ni en el hub.

Reglas de lectura (ADR-004, decisiones 7 y 8): un evento por message.id (el streaming repite el mensaje con
output_tokens creciente; queda el mayor), en todos los archivos a la vez (una sesión retomada copia el
historial); un archivo más corto que su offset se relee desde cero sin duplicar; una línea sin su salto final
(a medio escribir) no se lee hasta que se completa. Un campo ausente queda en NULL, nunca en 0.
"""
import fcntl
import glob
import json
import os
import sqlite3
import sys
from urllib.parse import quote
from datetime import date, datetime, timedelta, timezone

HERE = os.path.dirname(os.path.realpath(__file__))
sys.path.insert(0, HERE)
from usage import project_name  # noqa: E402  (el mismo nombre de proyecto que bk stats)
import prices  # noqa: E402  (la semilla de model_prices)

BACKFILL_DAYS = 60
BLOCK = 256 * 1024   # lo máximo que el ingest lee de un transcript de una vez

COLUMNS = ("event_id", "occurred_at", "source", "provider", "model", "harness", "session_id", "project",
           "input_tokens", "output_tokens", "cache_read_tokens", "cache_write_tokens", "cache_write_1h_tokens",
           "reasoning_tokens", "quality", "raw_ref")

# Migraciones hacia adelante: (versión, [sentencias]). Nunca se edita una ya publicada: se agrega la siguiente.
MIGRATIONS = [
    (1, [
        """CREATE TABLE IF NOT EXISTS usage_events (
            event_id TEXT PRIMARY KEY,
            occurred_at TEXT,
            source TEXT NOT NULL,
            provider TEXT NOT NULL,
            model TEXT,
            harness TEXT NOT NULL,
            session_id TEXT,
            project TEXT,
            input_tokens INTEGER,
            output_tokens INTEGER,
            cache_read_tokens INTEGER,
            cache_write_tokens INTEGER,
            cache_write_1h_tokens INTEGER,
            reasoning_tokens INTEGER,
            quality TEXT NOT NULL CHECK (quality IN ('reported', 'derived', 'backfill')),
            raw_ref TEXT
        )""",
        "CREATE INDEX IF NOT EXISTS usage_events_occurred_at ON usage_events (occurred_at)",
        "CREATE INDEX IF NOT EXISTS usage_events_session ON usage_events (session_id)",
        """CREATE TABLE IF NOT EXISTS ingestion_sources (
            path TEXT PRIMARY KEY,
            offset INTEGER NOT NULL,
            size INTEGER NOT NULL,
            errors INTEGER NOT NULL DEFAULT 0,
            updated_at TEXT NOT NULL
        )""",
    ]),
    # 2: un solo formato de occurred_at (milisegundos y Z). El backfill de la versión 1 guardaba «…T12:00:00Z»,
    # que como texto ordena distinto que «…T12:00:00.500Z» de los transcripts.
    (2, [
        "UPDATE usage_events SET occurred_at = substr(occurred_at, 1, 19) || '.000Z' "
        "WHERE occurred_at GLOB '[0-9][0-9][0-9][0-9]-[0-9][0-9]-[0-9][0-9]T[0-9][0-9]:[0-9][0-9]:[0-9][0-9]Z'",
    ]),
    (3, [
        # Un vínculo sesión -> tarea (#106). Una sola fila vigente por sesión; lo reemplazado queda con superseded_at.
        """CREATE TABLE IF NOT EXISTS attribution_links (
            id INTEGER PRIMARY KEY AUTOINCREMENT,
            session_id TEXT NOT NULL,
            project TEXT,
            task_id TEXT,
            role TEXT,
            issue INTEGER,
            pr INTEGER,
            level TEXT NOT NULL CHECK (level IN ('direct', 'inferred', 'unattributed')),
            method TEXT NOT NULL,
            evidence TEXT NOT NULL CHECK (trim(evidence) <> ''),
            ts TEXT NOT NULL,
            superseded_at TEXT
        )""",
        "CREATE UNIQUE INDEX IF NOT EXISTS attribution_current ON attribution_links (session_id) WHERE superseded_at IS NULL",
    ]),
    # #108: precios fechados del costo «≈ API». Una fila por (modelo, categoría, valid_from): cambiar una tarifa es agregar
    # una fila con su valid_from, nunca editar la anterior. La semilla son los precios que tenía usage.PRICES.
    (4, [
        """CREATE TABLE IF NOT EXISTS model_prices (
            provider TEXT NOT NULL,
            model TEXT NOT NULL,
            category TEXT NOT NULL CHECK (category IN ('input', 'output', 'cache_read', 'cache_write_5m', 'cache_write_1h')),
            usd_per_million REAL NOT NULL,
            valid_from TEXT NOT NULL,
            source TEXT NOT NULL,
            PRIMARY KEY (provider, model, category, valid_from)
        )""",
        *[("INSERT OR IGNORE INTO model_prices (provider, model, category, usd_per_million, valid_from, source) "
           "VALUES (?, ?, ?, ?, ?, ?)", row) for row in prices.seed_rows()],
    ]),
    (5, [
        # La conciliación de un rollout de Codex (#107): la suma de sus eventos contra el último total_token_usage.
        """CREATE TABLE IF NOT EXISTS codex_reconciliation (
            path TEXT PRIMARY KEY,
            session_id TEXT NOT NULL,
            status TEXT NOT NULL CHECK (status IN ('ok', 'mismatch', 'reset', 'unverified')),
            events_tokens INTEGER,
            reported_tokens INTEGER,
            compaction_tokens INTEGER,
            note TEXT,
            updated_at TEXT NOT NULL
        )""",
    ]),
    (6, [
        # #110: las marcas de cambios (un commit, un ADR, una lección aceptada) y el desenlace de cada PR (mergeado o
        # cerrado sin merge, con su fecha), para comparar períodos desde el store o desde un export, sin red.
        """CREATE TABLE IF NOT EXISTS insight_marks (
            id INTEGER PRIMARY KEY AUTOINCREMENT,
            ref TEXT NOT NULL CHECK (trim(ref) <> ''),
            kind TEXT NOT NULL CHECK (kind IN ('commit', 'adr', 'lesson', 'other')),
            note TEXT NOT NULL CHECK (trim(note) <> ''),
            day TEXT NOT NULL,
            created_at TEXT NOT NULL,
            UNIQUE (ref, note)
        )""",
        """CREATE TABLE IF NOT EXISTS pr_outcomes (
            project TEXT NOT NULL,
            pr INTEGER NOT NULL,
            issue INTEGER,
            state TEXT NOT NULL CHECK (state IN ('merged', 'closed')),
            merged_at TEXT,
            fetched_at TEXT NOT NULL,
            PRIMARY KEY (project, pr)
        )""",
    ]),
    # 7 (#136): pr_outcomes guarda también lo que efficiency muestra de cada PR (título, inicio, rondas de review y sus
    # bloqueantes, en JSON) y deja pasar los PRs abiertos. SQLite no cambia un CHECK: la tabla se rehace y se copia.
    (7, [
        """CREATE TABLE pr_outcomes_v7 (
            project TEXT NOT NULL,
            pr INTEGER NOT NULL,
            issue INTEGER,
            state TEXT NOT NULL CHECK (state IN ('merged', 'closed', 'open')),
            merged_at TEXT,
            fetched_at TEXT NOT NULL,
            title TEXT,
            created_at TEXT,
            reviews INTEGER,
            blockers TEXT,
            PRIMARY KEY (project, pr)
        )""",
        "INSERT INTO pr_outcomes_v7 (project, pr, issue, state, merged_at, fetched_at) "
        "SELECT project, pr, issue, state, merged_at, fetched_at FROM pr_outcomes",
        "DROP TABLE pr_outcomes",
        "ALTER TABLE pr_outcomes_v7 RENAME TO pr_outcomes",
    ]),
]

_RANK = "CASE {} WHEN 'reported' THEN 3 WHEN 'derived' THEN 2 WHEN 'backfill' THEN 1 ELSE 0 END"
# Decisión 8: si el evento ya existe, gana la quality más fuerte; con la misma, el de mayor output (el streaming crece); si empatan, se queda el que ya estaba.
UPSERT = (
    f"INSERT INTO usage_events ({', '.join(COLUMNS)}) VALUES ({', '.join('?' * len(COLUMNS))}) "
    "ON CONFLICT(event_id) DO UPDATE SET "
    + ", ".join(f"{c} = excluded.{c}" for c in COLUMNS[1:])
    + f" WHERE {_RANK.format('excluded.quality')} > {_RANK.format('usage_events.quality')}"
    f" OR ({_RANK.format('excluded.quality')} = {_RANK.format('usage_events.quality')}"
    " AND COALESCE(excluded.output_tokens, -1) > COALESCE(usage_events.output_tokens, -1))"
)


def insights_dir():
    state = os.environ.get("XDG_STATE_HOME") or os.path.expanduser("~/.local/state")
    return os.path.join(state, "bk", "insights")


def _private_dir(path):
    os.makedirs(path, mode=0o700, exist_ok=True)
    os.chmod(path, 0o700)


def connect(path=None):
    """Abre (y migra) el store. Carpeta 0700, base 0600 desde que se crea."""
    d = insights_dir()
    _private_dir(d)
    path = path or os.path.join(d, "usage.db")
    os.close(os.open(path, os.O_CREAT | os.O_RDWR, 0o600))
    os.chmod(path, 0o600)
    conn = sqlite3.connect(path, timeout=30)
    migrate(conn)
    return conn


def connect_ro(timeout=0.5):
    """Abre el store solo para leer (URI mode=ro): no crea la carpeta ni el archivo ni migra, y espera `timeout`
    como mucho si una ingesta lo tiene tomado. Para el pie, el riel y el hub, que no pueden quedarse esperando.
    Si no existe, está vacío o es de otro schema que este bk, levanta: quien lo llama dice N/D (no hay caché, #111)."""
    path = os.path.join(insights_dir(), "usage.db")
    if not os.path.isfile(path):
        raise FileNotFoundError(f"no hay store en {path}")
    conn = sqlite3.connect(f"file:{quote(path)}?mode=ro", uri=True, timeout=timeout)
    try:
        version = conn.execute("SELECT COALESCE(MAX(version), 0) FROM schema_version").fetchone()[0]
        if version != MIGRATIONS[-1][0]:
            raise RuntimeError(f"el store es del schema {version}, este bk usa el {MIGRATIONS[-1][0]}")
    except BaseException:
        conn.close()
        raise
    return conn


def migrate(conn):
    conn.execute("CREATE TABLE IF NOT EXISTS schema_version (version INTEGER PRIMARY KEY, applied_at TEXT NOT NULL)")
    current = conn.execute("SELECT COALESCE(MAX(version), 0) FROM schema_version").fetchone()[0]
    latest = MIGRATIONS[-1][0]
    if current > latest:
        raise RuntimeError(f"el store es de una versión más nueva (schema {current}) que este bk (schema {latest})")
    for version, statements in MIGRATIONS:
        if version <= current:
            continue
        # El módulo sqlite3 no abre transacción antes de un CREATE: BEGIN a mano para que la migración entre entera o no
        # entre; con IF NOT EXISTS, una pasada que quedó a medias se termina sola.
        conn.execute("BEGIN")
        try:
            for stmt in statements:
                conn.execute(*((stmt,) if isinstance(stmt, str) else stmt))
            conn.execute("INSERT INTO schema_version (version, applied_at) VALUES (?, ?)", (version, _now()))
            conn.execute("COMMIT")
        except BaseException:
            conn.execute("ROLLBACK")
            raise
    conn.commit()


def _now():
    return datetime.now(timezone.utc).strftime("%Y-%m-%dT%H:%M:%SZ")


def _int(x):
    return x if isinstance(x, int) and not isinstance(x, bool) else None


def _iso(ts):
    """Un timestamp de transcript como UTC ISO 8601 con milisegundos; None si no se entiende."""
    try:
        t = datetime.fromisoformat(str(ts).replace("Z", "+00:00"))
    except ValueError:
        return None
    if t.tzinfo is None:
        t = t.replace(tzinfo=timezone.utc)
    return t.astimezone(timezone.utc).isoformat(timespec="milliseconds").replace("+00:00", "Z")


def claude_event(e, ref):
    """La fila `assistant` de un transcript como evento del contrato; None si no trae uso. Solo copia números e
    identificadores: ni el contenido del mensaje ni nada de lo que lo rodea."""
    if e.get("type") != "assistant":
        return None
    m = e.get("message") or {}
    u, mid = m.get("usage"), m.get("id")
    if not isinstance(u, dict) or not mid or m.get("model") == "<synthetic>":
        return None
    cwd = e.get("cwd")
    return {
        "event_id": f"claude:{mid}",
        "occurred_at": _iso(e.get("timestamp")) if e.get("timestamp") else None,
        "source": "claude-transcript",
        "provider": "anthropic",
        "model": m.get("model") or None,
        "harness": "claude-code",
        "session_id": e.get("sessionId") or None,
        "project": project_name(cwd) if cwd else None,
        "input_tokens": _int(u.get("input_tokens")),
        "output_tokens": _int(u.get("output_tokens")),
        "cache_read_tokens": _int(u.get("cache_read_input_tokens")),
        "cache_write_tokens": _int(u.get("cache_creation_input_tokens")),
        "cache_write_1h_tokens": _int((u.get("cache_creation") or {}).get("ephemeral_1h_input_tokens")),
        "reasoning_tokens": _int((u.get("output_tokens_details") or {}).get("thinking_tokens")),
        "quality": "reported",
        "raw_ref": ref,
    }


def upsert(conn, events):
    conn.executemany(UPSERT, [tuple(ev[c] for c in COLUMNS) for ev in events])


def ingest_file(conn, path):
    """Lee lo nuevo de un transcript. Los eventos y el offset entran en la misma transacción: un corte a la
    mitad deja el offset donde estaba y la próxima pasada repite lo mismo sin duplicar. Devuelve el tamaño leído."""
    size = os.path.getsize(path)
    row = conn.execute("SELECT offset, errors FROM ingestion_sources WHERE path = ?", (path,)).fetchone()
    off, errors = row if row else (0, 0)
    if size < off:   # el archivo se acortó (reescrito): de cero, y los errores de antes ya no valen
        off, errors = 0, 0
    if row and size == off:
        return 0
    events, total, pos, partial = [], 0, off, []   # pos: dónde empieza la línea que se está armando (partial)
    remaining = size - off

    def take(raw, at):
        nonlocal errors
        text = raw.strip()
        if not text:
            return
        if b'"usage"' not in raw:
            if not text.startswith(b"{"):   # lo que no parece JSON es una línea rota
                errors += 1
            return
        try:
            e = json.loads(raw)
        except ValueError:
            errors += 1
            return
        ev = claude_event(e, f"{path}:{at}") if isinstance(e, dict) else None
        if ev:
            events.append(ev)

    with open(path, "rb") as f:
        f.seek(off)
        while remaining > 0:
            chunk = f.read(min(BLOCK, remaining))   # nunca más de un bloque a la vez
            if not chunk:
                break
            remaining -= len(chunk)
            *lines, rest = chunk.split(b"\n")
            for raw in lines:
                raw = b"".join(partial) + raw
                take(raw, pos)
                pos += len(raw) + 1
                partial = []
            if rest:
                partial.append(rest)
            if events:   # a la base cada bloque (en la misma transacción abierta): la memoria no crece con los eventos
                upsert(conn, events)
                total += len(events)
                events = []
    end = pos - off   # solo hasta la última línea completa: la siguiente puede estar a medio escribir
    with conn:
        upsert(conn, events)
        total += len(events)
        conn.execute(
            "INSERT INTO ingestion_sources (path, offset, size, errors, updated_at) VALUES (?, ?, ?, ?, ?) "
            "ON CONFLICT(path) DO UPDATE SET offset = excluded.offset, size = excluded.size, "
            "errors = excluded.errors, updated_at = excluded.updated_at",
            (path, off + end, size, errors, _now()))
    return total


def ingest_claude(conn, projects=None):
    projects = projects or os.path.expanduser("~/.claude/projects")
    files = unreadable = events = 0
    for path in sorted(glob.glob(os.path.join(projects, "**", "*.jsonl"), recursive=True)):
        try:
            n = ingest_file(conn, path)
        except OSError:
            conn.rollback()   # lo que se alcanzó a guardar de este archivo no se confirma sin su offset
            unreadable += 1
            continue
        files += 1 if n else 0
        events += n
    return {"files": files, "events": events, "unreadable": unreadable}


def backfill(conn, stats=None, today=None):
    """Importa la caché de `bk stats` (los últimos 60 días) como quality backfill. Es el mismo message.id que el del
    transcript, así que donde el transcript todavía existe gana el reported (UPSERT) y no hay doble conteo."""
    stats = stats or os.path.expanduser("~/.cache/barrilete/stats.json")
    try:
        with open(stats) as f:
            msgs = (json.load(f) or {}).get("msgs") or {}
    except (OSError, ValueError, AttributeError):
        return 0
    cutoff = ((today or date.today()) - timedelta(days=BACKFILL_DAYS)).isoformat()
    events = []
    for mid, r in msgs.items():
        if not isinstance(r, list) or len(r) != 8 or not isinstance(r[0], str) or r[0] < cutoff:
            continue
        day, model, project, inp, out, cw5, cw1h, cr = r
        nums = [_int(x) for x in (inp, out, cw5, cw1h, cr)]
        if None in nums:
            continue
        inp, out, cw5, cw1h, cr = nums
        events.append({
            "event_id": f"claude:{mid}", "occurred_at": f"{day}T12:00:00.000Z", "source": "stats-cache",
            "provider": "anthropic", "model": None if model in (None, "?") else model, "harness": "claude-code",
            "session_id": None, "project": None if project in (None, "?") else project,
            "input_tokens": inp, "output_tokens": out, "cache_read_tokens": cr,
            "cache_write_tokens": cw5 + cw1h, "cache_write_1h_tokens": cw1h, "reasoning_tokens": None,
            "quality": "backfill", "raw_ref": None,
        })
    with conn:
        upsert(conn, events)
    return len(events)


def day_totals(conn, day=None):
    """Los totales de Claude Code de un día local con las mismas cuentas que `bk tokens` (lib/usage.py): «tokens» es
    entrada + salida + escritura de caché, sin las lecturas de caché."""
    d = day or date.today()
    if isinstance(d, str):
        d = date.fromisoformat(d)
    start = datetime(d.year, d.month, d.day).astimezone()   # medianoche local
    lo = start.astimezone(timezone.utc).strftime("%Y-%m-%dT%H:%M:%S.000Z")
    hi = (start + timedelta(days=1)).astimezone(timezone.utc).strftime("%Y-%m-%dT%H:%M:%S.000Z")
    n, i, o, cw, cw1h, cr = conn.execute(
        "SELECT COUNT(*), COALESCE(SUM(input_tokens), 0), COALESCE(SUM(output_tokens), 0), "
        "COALESCE(SUM(cache_write_tokens), 0), COALESCE(SUM(cache_write_1h_tokens), 0), "
        "COALESCE(SUM(cache_read_tokens), 0) FROM usage_events WHERE harness = 'claude-code' AND occurred_at >= ? AND occurred_at < ?",
        (lo, hi)).fetchone()
    return {"messages": n, "tokens": i + o + cw,
            "breakdown": {"in": i, "out": o, "cw5": max(cw - cw1h, 0), "cw1h": cw1h, "cr": cr}}


USAGE = """uso: bk insights ingest [--json]
  Lee lo nuevo de ~/.claude/projects (subagentes incluidos), de $CODEX_HOME/sessions (rollouts de Codex) y la caché de `bk stats` hacia
  ${XDG_STATE_HOME:-~/.local/state}/bk/insights/usage.db. A pedido y antes de cada consulta de `bk insights`; idempotente, con lock; no corre en hooks, ni en el pie de tmux ni en el hub.
     bk insights attribute [--json]
  Recalcula a qué tarea, rol, issue y PR pertenece cada sesión (inferred o unattributed, con su evidencia)."""


def _locked(argv, work):
    """Corre work(conn) -> (resumen, texto) con el lock del store (una sola corrida a la vez), best-effort."""
    as_json = "--json" in argv
    d = insights_dir()
    _private_dir(d)
    fd = os.open(os.path.join(d, "usage.lock"), os.O_CREAT | os.O_RDWR, 0o600)
    try:
        fcntl.flock(fd, fcntl.LOCK_EX | fcntl.LOCK_NB)
    except OSError:
        if as_json:
            print(json.dumps({"skipped": "otra ingesta en curso"}))
        else:
            print("otra ingesta en curso: no hago nada (volvé a correrlo cuando termine)")
        os.close(fd)
        return 0
    conn = None
    try:
        conn = connect()
        res, text = work(conn)
    except Exception as ex:   # best-effort: un mensaje, no un traceback
        print(f"bk insights: {ex}", file=sys.stderr)
        return 1
    finally:
        if conn:
            conn.close()
        os.close(fd)
    print(json.dumps(res) if as_json else text)
    return 0


def _ingest(conn):
    import insights_codex   # perezoso: él importa este módulo
    before = conn.execute("SELECT COUNT(*) FROM usage_events").fetchone()[0]
    res = ingest_claude(conn)
    res["codex"] = insights_codex.ingest_codex(conn)
    res["backfill"] = backfill(conn)
    total = conn.execute("SELECT COUNT(*) FROM usage_events").fetchone()[0]
    res["new_events"], res["total_events"] = total - before, total
    res["errors"] = conn.execute("SELECT COALESCE(SUM(errors), 0) FROM ingestion_sources").fetchone()[0]
    return res, (f"✿ insights: {res['new_events']} eventos nuevos (total {res['total_events']}) · "
                 f"{res['files']} transcripts y {res['codex']['files']} rollouts de Codex con novedades "
                 f"(sin conciliar {res['codex']['unreconciled']}) · backfill {res['backfill']} · "
                 f"líneas rotas {res['errors']} · sin leer {res['unreadable'] + res['codex']['unreadable']}")


def cmd_ingest(argv):
    return _locked(argv, _ingest)


def cmd_attribute(argv):
    import insights_attribution   # perezoso: él importa este módulo
    return _locked(argv, insights_attribution.run)


def main(argv):
    if argv[:1] == ["ingest"]:
        return cmd_ingest(argv[1:])
    if argv[:1] == ["attribute"]:
        return cmd_attribute(argv[1:])
    print(USAGE, file=sys.stderr if argv and argv[0] not in ("-h", "--help", "help") else sys.stdout)
    return 0 if not argv or argv[0] in ("-h", "--help", "help") else 2


if __name__ == "__main__":
    sys.exit(main(sys.argv[1:]))
