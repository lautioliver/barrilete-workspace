#!/usr/bin/env python3
"""Contexto de la sesión de Codex enfocada, leído de sus rollouts locales.

Codex guarda cada sesión en CODEX_HOME/sessions/**/rollout-*.jsonl. Su primera línea (session_meta) dice la
carpeta; cada turno deja un event_msg token_count con last_token_usage.input_tokens: el contexto que mandó ese
turno (lo mismo que context_tokens() de usage.py para Claude). El umbral y los niveles son los de bk context.

Con la terminal enfocada (la dirección de Herdr, t7, o el pane de tmux), la sesión es la que el hook de bk
(hooks/codex_handoff.py) registró para esa terminal: <BK_AGENT_STATE_DIR>/<sesión>.json con "pane" y
"provider": "codex". Si la terminal no tiene registro (el hook no está instalado, o no es una terminal de Codex),
se elige por carpeta.

Sin evidencia suficiente no se adivina: el resultado trae "tokens": null y "unknown" con el motivo. Eso pasa si
no hay sesión de Codex en la carpeta, si hay dos activas a la vez y la terminal no dice cuál es (no se sabe cuál
es la enfocada), si la sesión registrada para la terminal no tiene rollout o si todavía no informó uso.
"""
import glob
import json
import os
import sys
import time

sys.path.insert(0, os.path.dirname(os.path.abspath(__file__)))
import usage as U   # noqa: E402  (umbral, niveles, TAIL)

ACTIVE_S = 10 * 60   # una sesión escrita en los últimos 10 min se considera activa
_meta_cache = {}     # ruta -> (carpeta, id de la sesión) de su session_meta
_tail_cache = {}     # ruta -> (tamaño, input_tokens del último token_count o None)


def codex_home(home=None):
    return home or os.environ.get("CODEX_HOME") or os.path.expanduser("~/.codex")


def _meta_of(path):
    """(carpeta, id) de la sesión (session_meta de la primera línea), o ("", "") si no se entiende."""
    if path in _meta_cache:
        return _meta_cache[path]
    cwd = sid = ""
    try:
        with open(path, "rb") as f:
            e = json.loads(f.readline())
        p = e.get("payload") if isinstance(e, dict) else None
        if isinstance(e, dict) and e.get("type") == "session_meta" and isinstance(p, dict):
            cwd, sid = str(p.get("cwd") or ""), str(p.get("id") or "")
    except (OSError, ValueError):
        pass
    if cwd:   # un archivo que todavía se escribe no tiene session_meta completo: no se guarda el vacío
        _meta_cache[path] = (cwd, sid)
    return cwd, sid


def state_dir_of(state_dir=None):
    """Donde escribe hooks/codex_handoff.py: la misma variable y el mismo por defecto."""
    return state_dir or os.environ.get("BK_AGENT_STATE_DIR") or os.path.expanduser("~/.cache/sketchybar/agents")


def session_of_terminal(terminal, state_dir=None):
    """El id de la sesión de Codex que el hook registró para esa terminal (la más reciente), o "" si no hay.

    Los registros de Claude viven en la misma carpeta pero no traen "provider": no cuentan."""
    if not terminal:
        return ""
    best = (-1.0, "")
    for f in glob.glob(os.path.join(state_dir_of(state_dir), "*.json")):
        try:
            with open(f, encoding="utf-8") as fh:
                s = json.load(fh)
        except (OSError, ValueError):
            continue
        if not isinstance(s, dict) or s.get("provider") != "codex" or s.get("pane") != terminal:
            continue
        ts = s.get("ts")
        ts = float(ts) if isinstance(ts, (int, float)) and not isinstance(ts, bool) else 0.0
        if ts > best[0]:
            best = (ts, os.path.basename(f)[:-len(".json")])
    return best[1]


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


def _mtime(path):
    try:
        return os.path.getmtime(path)
    except OSError:
        return 0.0


def _same_dir(a, b):
    return os.path.realpath(a) == os.path.realpath(b)


def _unknown(limit, why):
    return {"level": "", "limit": limit, "tokens": None, "unknown": why}


def _result(limit, path):
    tokens = _tail_tokens(path)
    if tokens is None:
        return _unknown(limit, "Codex todavía no informó el uso de contexto")
    return {"level": U.ctx_level(tokens), "limit": limit, "tokens": tokens, "unknown": ""}


def context_of_codex(cwd, home=None, now=None, terminal="", state_dir=None):
    """El contexto de la sesión de Codex enfocada: {"tokens", "level", "limit", "unknown"}.

    Con `terminal`, la sesión que el hook registró para ella; sin registro, la de la carpeta `cwd`.
    "unknown" vacío cuando hay tokens; si no, el motivo (y tokens None). Siempre devuelve el umbral en uso."""
    now = time.time() if now is None else now
    limit = U.ctx_limit()
    rollouts = glob.glob(os.path.join(codex_home(home), "sessions", "**", "rollout-*.jsonl"), recursive=True)
    sid = session_of_terminal(terminal, state_dir)
    if sid:
        mine = [f for f in rollouts if _meta_of(f)[1] == sid]
        if not mine:   # nunca el de otra sesión de la carpeta: la de esta terminal es otra
            return _unknown(limit, "no está el registro de la sesión de Codex de esta terminal")
        return _result(limit, max(mine, key=_mtime))
    if not cwd:
        return _unknown(limit, "no hay carpeta")
    found = []
    for f in rollouts:
        c = _meta_of(f)[0]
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
    return _result(limit, found[0][1])


if __name__ == "__main__":
    print(json.dumps(context_of_codex(sys.argv[1] if len(sys.argv) > 1 else os.getcwd()), ensure_ascii=False))
