#!/usr/bin/env python3
"""Adapter de Codex del store de BK Insights (ADR-004, #107): CODEX_HOME/sessions/**/rollout-*.jsonl -> usage_events.

Reglas (ADR-004, decisiones 7-9 y la matriz de Codex):
- La fuente es `token_usage_record`, un evento por `response_id` (`codex:<response_id>`, quality reported). Los
  `token_count` dan eventos `derived` solo en el tramo anterior al primer record (o en un rollout sin ninguno), a
  partir de `last_token_usage`, con id `codex:<session_id>:<ordinal del token_count en el archivo>`; nunca se suman
  las dos fuentes. Un `token_count` sin `info` no es un evento ni un 0, y uno que repite el acumulado anterior (sin
  uso nuevo) tampoco.
- `input_tokens` de Codex incluye `cached_input_tokens`: va a las categorías excluyentes del contrato
  (input = input - cached, cache_read = cached). La salida incluye el razonamiento.
- El modelo es el del `turn_context` del turno del record, no el de la sesión (un rollout puede cambiar de modelo).
  El proyecto sale de `session_meta.cwd`.
- Conciliación: la suma de los eventos (sin la llamada de compactación, que entra en el record pero no en
  `total_token_usage`) se compara con el último `total_token_usage` del rollout y el resultado queda en
  `codex_reconciliation`: ok · mismatch · reset (el acumulado retrocedió) · unverified (sin acumulado). Nunca se
  corrige ni se inventa un delta.
- Incremental por archivo: un rollout que no cambió no se relee; uno que creció se relee entero (el modelo y el
  acumulado dependen de lo anterior) por bloques, sin cargarlo en memoria, y la reingesta es idempotente. Una línea
  sin su salto final (a medio escribir) no se lee hasta que se completa.
Solo metadatos: ningún campo copia el texto de una fila.
"""
import glob
import json
import os
import sqlite3
import sys

HERE = os.path.dirname(os.path.realpath(__file__))
sys.path.insert(0, HERE)
import insights_store as S  # noqa: E402
from usage import project_name  # noqa: E402

MAX_LINE = 16 * 1024 * 1024   # una línea más larga (un historial reemplazado, por ejemplo) no se guarda en memoria
MARKERS = (b'"token_usage_record"', b'"token_count"', b'"turn_context"', b'"session_meta"', b'"compacted"')
FIELDS = ("input_tokens", "cached_input_tokens", "output_tokens", "reasoning_output_tokens")


def codex_home():
    return os.environ.get("CODEX_HOME") or os.path.expanduser("~/.codex")


def _lines(f, size):
    """(inicio, fin, línea) de cada línea completa hasta `size`; la línea es None si pasa de MAX_LINE."""
    start = cur = 0
    buf, over, remaining = [], False, size
    while remaining > 0:
        chunk = f.read(min(S.BLOCK, remaining))
        if not chunk:
            break
        remaining -= len(chunk)
        *whole, rest = chunk.split(b"\n")
        for part in whole:
            cur += len(part)
            if not over:
                buf.append(part)
            yield start, start + cur + 1, (None if over or cur > MAX_LINE else b"".join(buf))
            start += cur + 1
            cur, buf, over = 0, [], False
        cur += len(rest)
        if cur > MAX_LINE:
            buf, over = [], True
        elif not over:
            buf.append(rest)


def _str(x):
    return x if isinstance(x, str) and x else None


def _count(x):
    """Un contador de SQLite (entero de 64 bits con signo); lo demás es desconocido."""
    x = S._int(x)
    return x if x is not None and -2**63 <= x < 2**63 else None


def _usage(u):
    """(input, cached, output, reasoning, cache_write) de un bloque de uso, o None si no trae lo mínimo."""
    if not isinstance(u, dict):
        return None
    vals = [_count(u.get(k)) for k in FIELDS]
    if vals[0] is None or vals[2] is None:
        return None
    return vals + [_count(u.get("cache_write_input_tokens"))]


def _event(event_id, ts, model, sid, cwd, u, quality, ref):
    inp, cached, out, reasoning, cw = u
    return {
        "event_id": event_id, "occurred_at": S._iso(ts) if _str(ts) else None, "source": "codex-rollout",
        "provider": "openai", "model": model or None, "harness": "codex", "session_id": sid or None,
        "project": project_name(cwd) if cwd else None,
        # el input de Codex ya incluye la caché: sin cached (ausente), la parte sin cachear no se sabe
        "input_tokens": None if cached is None else max(inp - cached, 0), "output_tokens": out,
        "cache_read_tokens": cached, "cache_write_tokens": cw, "cache_write_1h_tokens": None,
        "reasoning_tokens": reasoning, "quality": quality, "raw_ref": ref,
    }


def parse_rollout(path, size):
    """Lee el rollout hasta `size`. Devuelve (eventos, conciliación o None, líneas rotas, offset de la última línea completa)."""
    events, raws = [], []   # raws[i]: el uso crudo y el response_id de events[i], para conciliar
    sid = cwd = None
    models, current_model = {}, None
    seen_record, ordinal, errors, end = False, 0, 0, 0
    last_total = prev_total = None
    reset = False
    compaction = set()
    stem = os.path.basename(path)[:-len(".jsonl")]   # el id del derived si el rollout no trae session_meta
    with open(path, "rb") as f:
        for start, end_, raw in _lines(f, size):
            end = end_
            if raw is None or not any(m in raw for m in MARKERS):
                continue
            try:
                e = json.loads(raw)
            except ValueError:
                errors += 1
                continue
            p = e.get("payload") if isinstance(e, dict) else None
            if not isinstance(p, dict):
                continue
            kind, ts, ref = e.get("type"), e.get("timestamp"), f"{path}:{start}"
            if kind == "session_meta":
                if sid is None:   # el primero es el de este archivo; un segundo es el del hilo padre
                    sid, cwd = _str(p.get("session_id")) or _str(p.get("id")), _str(p.get("cwd"))
            elif kind == "turn_context":
                if _str(p.get("model")):
                    current_model = p["model"]
                    if _str(p.get("turn_id")):
                        models[p["turn_id"]] = p["model"]
            elif kind == "compacted":
                if _str(p.get("compaction_response_id")):
                    compaction.add(p["compaction_response_id"])
            elif kind == "token_usage_record":
                u, rid = _usage(p.get("usage")), _str(p.get("response_id"))
                if u is None or not rid:
                    continue
                seen_record = True
                tid = p.get("turn_id")
                model = models.get(tid) if _str(tid) else None
                events.append(_event(f"codex:{rid}", ts, model or current_model, sid or _str(p.get("session_id")),
                                     cwd, u, "reported", ref))
                raws.append((u, rid))
            elif kind == "event_msg" and p.get("type") == "token_count":
                ordinal += 1
                info = p.get("info")
                if not isinstance(info, dict):   # sin info: ni evento ni 0
                    continue
                total, last = _usage(info.get("total_token_usage")), _usage(info.get("last_token_usage"))
                if total is not None:
                    if prev_total is not None and any(a is not None and b is not None and a < b
                                                      for a, b in zip(total[:4], prev_total[:4])):
                        reset = True   # el acumulado retrocedió: lo de este tramo no concilia
                    repeated = prev_total is not None and total[:4] == prev_total[:4]
                    prev_total = last_total = total
                else:
                    repeated = False
                if not seen_record and last is not None and not repeated:
                    events.append(_event(f"codex:{sid or stem}:{ordinal}", ts, current_model, sid, cwd, last, "derived", ref))
                    raws.append((last, None))
    return events, _reconcile(raws, last_total, reset, compaction), errors, end, sid


def _reconcile(raws, last_total, reset, compaction):
    if not raws and last_total is None:
        return None
    comp = sum(u[0] + u[2] for u, rid in raws if rid in compaction)
    sums = [0, 0, 0, 0]
    for u, rid in raws:
        if rid in compaction:
            continue
        for i in range(4):
            sums[i] += u[i] or 0
    total = lambda v: None if v is None else v[0] + v[2]   # noqa: E731  (total_tokens de Codex: input + output)
    reported = total(last_total)
    if last_total is None:
        status, note = "unverified", "sin total_token_usage"
    elif reset:
        status, note = "reset", "el acumulado retrocedió"
    elif sums == [x or 0 for x in last_total[:4]]:
        status, note = "ok", None
    else:
        status = "mismatch"
        note = ", ".join(f"{k}: {s} vs {x}" for k, s, x in zip(FIELDS, sums, last_total[:4]) if s != (x or 0))
    return {"status": status, "events_tokens": sums[0] + sums[2], "reported_tokens": reported,
            "compaction_tokens": comp, "note": note}


def ingest_rollout(conn, path):
    """Lee un rollout si cambió. Los eventos, la conciliación y el offset entran en la misma transacción. Devuelve el
    número de eventos leídos (0 si no cambió)."""
    size = os.path.getsize(path)
    row = conn.execute("SELECT offset FROM ingestion_sources WHERE path = ?", (path,)).fetchone()
    if row and row[0] == size:
        return 0
    events, rec, errors, end, sid = parse_rollout(path, size)
    key = sid or os.path.basename(path)[:-len(".jsonl")]
    with conn:
        S.upsert(conn, events)
        if rec:
            conn.execute(
                "INSERT INTO codex_reconciliation (path, session_id, status, events_tokens, reported_tokens, "
                "compaction_tokens, note, updated_at) VALUES (?, ?, ?, ?, ?, ?, ?, ?) "
                "ON CONFLICT(path) DO UPDATE SET session_id = excluded.session_id, status = excluded.status, "
                "events_tokens = excluded.events_tokens, reported_tokens = excluded.reported_tokens, "
                "compaction_tokens = excluded.compaction_tokens, note = excluded.note, updated_at = excluded.updated_at",
                (path, key, rec["status"], rec["events_tokens"], rec["reported_tokens"], rec["compaction_tokens"],
                 rec["note"], S._now()))
        conn.execute(
            "INSERT INTO ingestion_sources (path, offset, size, errors, updated_at) VALUES (?, ?, ?, ?, ?) "
            "ON CONFLICT(path) DO UPDATE SET offset = excluded.offset, size = excluded.size, "
            "errors = excluded.errors, updated_at = excluded.updated_at",
            (path, end, size, errors, S._now()))
    return len(events)


def ingest_codex(conn, home=None):
    sessions = os.path.join(home or codex_home(), "sessions")
    files = unreadable = events = 0
    for path in sorted(glob.glob(os.path.join(sessions, "**", "rollout-*.jsonl"), recursive=True)):
        try:
            n = ingest_rollout(conn, path)
        except (OSError, ValueError, TypeError, OverflowError, sqlite3.DataError):   # un rollout roto no frena a los demás
            conn.rollback()
            unreadable += 1
            continue
        files += 1 if n else 0
        events += n
    unreconciled = conn.execute("SELECT COUNT(*) FROM codex_reconciliation WHERE status <> 'ok'").fetchone()[0]
    return {"files": files, "events": events, "unreadable": unreadable, "unreconciled": unreconciled}
