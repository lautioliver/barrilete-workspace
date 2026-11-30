#!/usr/bin/env python3
"""Contexto de la sesión de Codex enfocada, leído de sus rollouts locales.

Codex guarda cada sesión en CODEX_HOME/sessions/**/rollout-*.jsonl. Su primera línea (session_meta) dice la
carpeta; cada turno deja un event_msg token_count con last_token_usage.input_tokens: el contexto que mandó ese
turno (lo mismo que context_tokens() de usage.py para Claude). El umbral y los niveles son los de bk context.

Sin evidencia suficiente no se adivina: el resultado trae "tokens": null y "unknown" con el motivo. Eso pasa si
no hay sesión de Codex en la carpeta, si hay dos activas a la vez (no se sabe cuál es la enfocada) o si la
sesión todavía no informó uso.
"""
import glob
import json
import os
import sys
import time

sys.path.insert(0, os.path.dirname(os.path.abspath(__file__)))
import usage as U   # noqa: E402  (umbral, niveles, TAIL)

ACTIVE_S = 10 * 60   # una sesión escrita en los últimos 10 min se considera activa
_cwd_cache = {}      # ruta -> carpeta de su session_meta
_tail_cache = {}     # ruta -> (tamaño, input_tokens del último token_count o None)


def codex_home(home=None):
    return home or os.environ.get("CODEX_HOME") or os.path.expanduser("~/.codex")


def _cwd_of(path):
    """La carpeta de la sesión (session_meta de la primera línea), o "" si no se entiende."""
    if path in _cwd_cache:
        return _cwd_cache[path]
    cwd = ""
    try:
        with open(path, "rb") as f:
            e = json.loads(f.readline())
        p = e.get("payload") if isinstance(e, dict) else None
        if isinstance(e, dict) and e.get("type") == "session_meta" and isinstance(p, dict):
            cwd = str(p.get("cwd") or "")
    except (OSError, ValueError):
        pass
    if cwd:   # un archivo que todavía se escribe no tiene session_meta completo: no se guarda el vacío
        _cwd_cache[path] = cwd
    return cwd


def _last_count(path, start):
    """El input_tokens del último token_count con info desde `start` hasta el final, o None."""
    with open(path, "rb") as f:
        f.seek(max(0, start))
        data = f.read()
    for raw in reversed(data.splitlines()):
        if b'"token_count"' not in raw:
            continue
        try:
            e = json.loads(raw)
        except ValueError:
            continue   # la primera línea del pedazo puede venir cortada
        p = e.get("payload") if isinstance(e, dict) else None
        info = p.get("info") if isinstance(p, dict) and p.get("type") == "token_count" else None
        last = info.get("last_token_usage") if isinstance(info, dict) else None
        n = last.get("input_tokens") if isinstance(last, dict) else None
        if isinstance(n, int) and not isinstance(n, bool):
            return n
    return None


def _tail_tokens(path):
    """El contexto del último turno de un rollout. Lee solo el final y no lo vuelve a leer mientras no crezca."""
    try:
        size = os.path.getsize(path)
    except OSError:
        return None
    hit = _tail_cache.get(path)
    if hit and hit[0] == size:
        return hit[1]
    tokens = _last_count(path, size - U.TAIL)
    if tokens is None and size > U.TAIL:   # un evento enorme después del último token_count: buscar en todo
        tokens = _last_count(path, 0)
    _tail_cache[path] = (size, tokens)
    return tokens


def _same_dir(a, b):
    return os.path.realpath(a) == os.path.realpath(b)


def _unknown(limit, why):
    return {"level": "", "limit": limit, "tokens": None, "unknown": why}


def context_of_codex(cwd, home=None, now=None, terminal="", state_dir=None):
    """El contexto de la sesión de Codex enfocada en `cwd`: {"tokens", "level", "limit", "unknown"}.

    "unknown" vacío cuando hay tokens; si no, el motivo (y tokens None). Siempre devuelve el umbral en uso."""
    now = time.time() if now is None else now
    limit = U.ctx_limit()
    if not cwd:
        return _unknown(limit, "no hay carpeta")
    found = []
    for f in glob.glob(os.path.join(codex_home(home), "sessions", "**", "rollout-*.jsonl"), recursive=True):
        c = _cwd_of(f)
        if not c or not _same_dir(c, cwd):
            continue
        try:
            found.append((os.path.getmtime(f), f))
        except OSError:
            continue
    if not found:
        return _unknown(limit, "no hay sesión de Codex en esta carpeta")
    found.sort(reverse=True)
    if sum(1 for m, _ in found if now - m < ACTIVE_S) > 1:
        return _unknown(limit, "hay dos sesiones de Codex activas en esta carpeta")
    tokens = _tail_tokens(found[0][1])
    if tokens is None:
        return _unknown(limit, "Codex todavía no informó el uso de contexto")
    return {"level": U.ctx_level(tokens), "limit": limit, "tokens": tokens, "unknown": ""}


if __name__ == "__main__":
    print(json.dumps(context_of_codex(sys.argv[1] if len(sys.argv) > 1 else os.getcwd()), ensure_ascii=False))
