#!/usr/bin/env python3
"""Precios fechados del costo «≈ API» (ADR-004, #108).

Con suscripción no se paga por token: el costo es una referencia de «cuánto saldría por API», con el precio vigente
el día del evento. Los precios viven en la tabla `model_prices` del store de Insights (lib/insights_store.py); este
módulo trae la semilla con que se llena y la consulta. Sin store (o sin la tabla todavía, o si está tomado y no se
puede leer a tiempo) se usa la semilla: el costo no depende de que el store exista ni de que esté libre. (`bk tokens`
sí lee los tokens del store, que llena `bk insights ingest`; ADR-004, decisión 1.) Un modelo sin tarifa no cuesta 0: cost() da None (N/D).

Una tarifa es (proveedor, modelo, categoría, USD por millón, valid_from, fuente). Cambiar una tarifa es agregar una
fila con un valid_from nuevo: lo anterior no se toca, así el costo histórico no se mueve.
"""
import os
import sqlite3
from datetime import date

CATEGORIES = ("input", "output", "cache_read", "cache_write_5m", "cache_write_1h")
# category de cost() → clave de la fila de tokens (usage.row_of)
TOKEN_KEY = {"input": "in", "output": "out", "cache_read": "cr", "cache_write_5m": "cw5", "cache_write_1h": "cw1h"}

SEED_FROM = "1970-01-01"   # la semilla vale desde el principio: es el precio vigente al revisarla, aplicado hacia atrás
SEED_SOURCE = "https://platform.claude.com/docs/en/about-claude/pricing (revisada 2026-11-05)"
# USD por millón de tokens: input, output, cache read. Escritura de caché: x1.25 (5m) y x2 (1h) del input. Lectura de
# caché = x0.1 del input, salvo Opus 5.5 y Sonnet 5.5 (x0.05) y Fable 5.1 (x0.025).
SEED_RATES = {
    "claude-fable-5-1":  (10.00, 50.00, 0.25),
    "claude-fable-5":    (10.00, 50.00, 1.00),
    "claude-opus-5-5":   (4.00, 20.00, 0.20),
    "claude-opus-5":     (5.00, 25.00, 0.50),
    "claude-opus-4-8":   (5.00, 25.00, 0.50),
    "claude-opus-4-7":   (5.00, 25.00, 0.50),
    "claude-opus-4-6":   (5.00, 25.00, 0.50),
    "claude-sonnet-5-5": (2.00, 10.00, 0.10),
    "claude-sonnet-5":   (2.00, 10.00, 0.20),
    "claude-sonnet-4-6": (3.00, 15.00, 0.30),
    "claude-haiku-5-5":  (0.10, 0.50, 0.01),
    "claude-haiku-4-5":  (1.00, 5.00, 0.10),
}


def seed_rows():
    """Las filas de model_prices con que nace el store: (provider, model, category, usd_per_million, valid_from, source)."""
    rows = []
    for model, (inp, out, cr) in SEED_RATES.items():
        for cat, usd in zip(CATEGORIES, (inp, out, cr, inp * 1.25, inp * 2)):
            rows.append(("anthropic", model, cat, round(usd, 6), SEED_FROM, SEED_SOURCE))
    return rows


def db_path():
    state = os.environ.get("XDG_STATE_HOME") or os.path.expanduser("~/.local/state")
    return os.path.join(state, "bk", "insights", "usage.db")


def _build(rows):
    table = {}   # modelo → categoría → [(valid_from, usd)] de la fecha más vieja a la más nueva
    for _provider, model, cat, usd, valid_from, _source in rows:
        table.setdefault(model, {}).setdefault(cat, []).append((valid_from, usd))
    for cats in table.values():
        for lst in cats.values():
            lst.sort()
    return table


READ_TIMEOUT = 5   # segundos que espera un store tomado; el pie lo baja (lib/usage.py)
_cache = {}   # ruta → (mtime_ns, tamaño, tabla)


def load():
    """La tabla de tarifas: la del store si existe y tiene filas; si no, la semilla. Solo lee: nunca crea el store."""
    path = db_path()
    try:
        st = os.stat(path)
    except OSError:
        return _seed_table()
    key = (st.st_mtime_ns, st.st_size)
    hit = _cache.get(path)
    if hit and hit[0] == key:
        return hit[1]
    try:
        conn = sqlite3.connect(f"file:{path}?mode=ro", uri=True, timeout=READ_TIMEOUT)
        try:
            rows = conn.execute("SELECT provider, model, category, usd_per_million, valid_from, source FROM model_prices").fetchall()
        finally:
            conn.close()
    except sqlite3.Error:
        rows = []
    table = _build(rows) if rows else _seed_table()
    _cache[path] = (key, table)
    return table


_seed = []


def _seed_table():
    if not _seed:
        _seed.append(_build(seed_rows()))
    return _seed[0]


def rates_for(model, day=None):
    """{categoría: USD por millón} vigente ese día para el modelo, o None si no tiene tarifa completa. Un id con
    sufijo de fecha u otra variante usa el prefijo más largo que coincida. `day` es una fecha o un timestamp ISO
    (cuenta el día); sin él, hoy."""
    if not model:
        return None
    day = str(day)[:10] if day else date.today().isoformat()
    table = load()
    name = model if model in table else next((k for k in sorted(table, key=len, reverse=True) if model.startswith(k)), None)
    if name is None:
        return None
    rates = {}
    for cat in CATEGORIES:
        valid = [usd for valid_from, usd in table[name].get(cat, []) if valid_from <= day]
        if not valid:
            return None
        rates[cat] = valid[-1]
    return rates


def cost(model, u, day=None):
    """USD «≈ API» de una fila de tokens (in, out, cw5, cw1h, cr) con el precio vigente en `day`; None (N/D) sin tarifa."""
    rates = rates_for(model, day)
    if rates is None:
        return None
    return sum(u[TOKEN_KEY[cat]] * rates[cat] for cat in CATEGORIES) / 1e6
