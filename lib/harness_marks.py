"""Lector común de las marcas de sesión del supervisor (ADR-003; #39 Claude Code, #40 Codex).

Lee ${XDG_STATE_HOME:-~/.local/state}/bk/supervisor/sessions/<harness>-<session_id>.json y nunca escribe.
Una marca sola no prueba nada: quien la usa la contrasta con el proceso vivo. Acá solo se decide si el
archivo es confiable; ante cualquier duda, None (y el adaptador responde `unknown`).

Ruta validada: el harness sale de HARNESSES (nunca texto libre) y el session_id debe pasar SESSION_ID de
`lib/supervisor.py`, así que el nombre no puede salir de sessions/ ni leer la marca de otro harness. Se abre
sin seguir enlaces simbólicos y sin colgarse con un FIFO, con tamaño acotado y claves exactas del schema 1
(más las opcionales de cada harness). No registra ningún adaptador. Solo la biblioteca estándar.
"""
import json
import os

import supervisor as sv

MARK_SCHEMA = 1
BASE_KEYS = frozenset({"schema", "harness", "session_id", "pid", "process_start", "started_at", "ended_at",
                       "run_id", "lease_id"})
# Claves opcionales por harness (texto o null). Codex: `parent_thread_id` (un subagente comparte session_id
# con su padre) y `transport` (`app-server`); el adaptador las lee para dar unknown, nunca para acreditar.
HARNESSES = {"claude-code": frozenset(), "codex": frozenset({"parent_thread_id", "transport"})}
MAX_MARK_BYTES = 4096


def sessions_dir():
    return os.path.join(sv.STORE_DIR, "sessions")


def mark_path(harness, session_id):
    """La ruta de la marca, o None si el harness o el session_id no son válidos."""
    if not isinstance(harness, str) or harness not in HARNESSES:
        return None
    if not isinstance(session_id, str) or not sv.SESSION_ID.fullmatch(session_id):
        return None
    return os.path.join(sessions_dir(), f"{harness}-{session_id}.json")


def _uuid_or_none(value):
    if value is None:
        return True
    try:
        sv.identifier(value, "id")
    except ValueError:
        return False
    return True


def instant(value):
    """El instante UTC de un ISO con zona (supervisor.timestamp), o None si no lo es."""
    try:
        sv.timestamp(value, "timestamp")
        return sv.parse_time(value)
    except (ValueError, TypeError):
        return None


def read_mark(harness, session_id):
    """La marca validada de una sesión, o None si falta, no se puede leer o no es confiable."""
    path = mark_path(harness, session_id)
    if path is None:
        return None
    try:
        fd = os.open(path, os.O_RDONLY | getattr(os, "O_NOFOLLOW", 0) | getattr(os, "O_NONBLOCK", 0))
    except OSError:
        return None
    try:  # O_NONBLOCK: un FIFO en lugar de la marca se lee vacío en vez de colgar al supervisor
        raw = os.read(fd, MAX_MARK_BYTES + 1)
    except OSError:
        return None
    finally:
        os.close(fd)
    if len(raw) > MAX_MARK_BYTES:
        return None
    try:
        mark = json.loads(raw)
    except (ValueError, UnicodeDecodeError):
        return None
    extra = HARNESSES[harness]
    if not isinstance(mark, dict) or not BASE_KEYS <= set(mark) <= BASE_KEYS | extra:
        return None
    pid = mark["pid"]
    if (type(mark["schema"]) is not int or mark["schema"] != MARK_SCHEMA
            or mark["harness"] != harness or mark["session_id"] != session_id
            or type(pid) is not int or pid <= 0
            or not isinstance(mark["process_start"], str) or not 0 < len(mark["process_start"]) <= 64
            or instant(mark["started_at"]) is None
            or not (mark["ended_at"] is None or instant(mark["ended_at"]) is not None)
            or not _uuid_or_none(mark["run_id"]) or not _uuid_or_none(mark["lease_id"])
            or not all(mark[k] is None or isinstance(mark[k], str) for k in extra & set(mark))):
        return None
    if mark["ended_at"] is not None and instant(mark["ended_at"]) < instant(mark["started_at"]):
        return None
    return mark
