#!/usr/bin/env python3
"""Tokens del día de Claude Code y su costo ≈ API (equivalente por API).

Con suscripción no se paga por token: el costo es una referencia de "cuánto saldría por API".
Los números salen del store de Insights (lib/insights_store.py, ADR-004). Cada mensaje se cuenta una vez por
message.id (el streaming lo repite en varias líneas). El día es el local. Sin flag (una persona) ingiere antes de leer;
--json (el pie de tmux, el riel, el hub) lee el store sin ingerir.

Uso: usage.py [--json]      (sin flag: tabla para la terminal)
Estado: ~/.cache/barrilete/usage-<fecha>.json: sigue escribiéndose (lo lee herdr_hub.py) hasta #111, cuando el hub
pase al store y se borre.
"""
import glob
import json
import os
import re
import sys
import time
from datetime import date, datetime, timezone

sys.path.insert(0, os.path.dirname(os.path.realpath(__file__)))

PROJECTS = os.path.expanduser("~/.claude/projects")
CACHE_DIR = os.path.expanduser("~/.cache/barrilete")

from prices import cost  # noqa: E402,F401  precios fechados (tabla model_prices del store): una sola fuente


def row_of(u):
    """El `usage` de un mensaje de Claude Code como fila de cost(): in, out, cw5, cw1h, cr."""
    cc = u.get("cache_creation") or {}
    cw1h = cc.get("ephemeral_1h_input_tokens", 0) or 0
    cw = u.get("cache_creation_input_tokens", 0) or 0
    return {"in": u.get("input_tokens", 0) or 0, "out": u.get("output_tokens", 0) or 0,
            "cw5": max(cw - cw1h, 0), "cw1h": cw1h, "cr": u.get("cache_read_input_tokens", 0) or 0}


def context_tokens(u):
    """Cuánto contexto mandó ese turno: entrada + lo leído y escrito en cache. Es lo que se vuelve a leer
    (y a pagar) en cada llamada de la sesión: el número que conviene mirar para cortar sesiones largas."""
    r = row_of(u)
    return r["in"] + r["cw5"] + r["cw1h"] + r["cr"]


# Desde cuánto contexto avisar: ámbar y rojo (la persona eligió dos niveles, 2026-11-05). El rojo es el umbral:
# ahí el agente deja el resumen y bk abre el chat nuevo. Lo elige la persona con `bk context <n>` (o alt+h) y queda
# en ~/.config/bk/context (BK_CONTEXT_FILE lo cambia, para los tests); sin archivo, 200k, la ventana estándar de
# contexto de Claude. El ámbar (sugerir /clear o un chat nuevo al terminar) va en 3/4 del umbral.
CTX_DEFAULT = 200_000
CTX_MIN, CTX_MAX = 50_000, 2_000_000
_limit_cache = {}   # ruta -> (mtime, umbral)


def ctx_file():
    return os.environ.get("BK_CONTEXT_FILE") or os.path.expanduser("~/.config/bk/context")


def parse_ctx(s):
    """«200k», «200000», «1m», «1.5m» → tokens; None si no se entiende o queda fuera de CTX_MIN..CTX_MAX."""
    m = re.fullmatch(r"\s*(\d+(?:[.,]\d+)?)\s*([km]?)\s*", str(s or "").lower())
    if not m:
        return None
    n = float(m.group(1).replace(",", ".")) * {"": 1, "k": 1_000, "m": 1_000_000}[m.group(2)]
    n = int(round(n))
    return n if CTX_MIN <= n <= CTX_MAX else None


def ctx_limit():
    """El umbral elegido (tokens): el de ~/.config/bk/context si se entiende; si no, CTX_DEFAULT."""
    p = ctx_file()
    try:
        mt = os.path.getmtime(p)
    except OSError:
        return CTX_DEFAULT
    hit = _limit_cache.get(p)
    if hit and hit[0] == mt:
        return hit[1]
    try:
        with open(p) as f:
            n = parse_ctx(f.read()) or CTX_DEFAULT
    except OSError:
        n = CTX_DEFAULT
    _limit_cache[p] = (mt, n)
    return n


def ctx_limits():
    """(ámbar, rojo) en tokens: 3/4 del umbral y el umbral."""
    high = ctx_limit()
    return high * 3 // 4, high

_ctx_cache = {}   # ruta -> (tamaño, tokens)
TAIL = 512 * 1024


def transcript_of(sid):
    """La ruta del transcript de una sesión de Claude Code (o None)."""
    if not sid:
        return None
    hit = glob.glob(os.path.join(PROJECTS, "*", f"{sid}.jsonl"))
    return hit[0] if hit else None


def context_of(sid=None, path=None):
    """El contexto del último turno de una sesión (tokens), o None. Lee solo el final del transcript y no lo
    vuelve a leer mientras no crezca."""
    path = path or transcript_of(sid)
    if not path:
        return None
    try:
        size = os.path.getsize(path)
    except OSError:
        return None
    hit = _ctx_cache.get(path)
    if hit and hit[0] == size:
        return hit[1]
    tokens = _last_turn(path, size - TAIL)
    if tokens is None and size > TAIL:   # un tool_result enorme después del último turno: buscar en todo
        tokens = _last_turn(path, 0)
    _ctx_cache[path] = (size, tokens)
    return tokens


def context_of_cwd(cwd):
    """El contexto de la sesión de Claude Code más reciente de esa carpeta: {"tokens", "level", "limit"} o None.
    Claude guarda los transcripts en PROJECTS/<ruta con "-" en todo lo que no es letra o número>; una carpeta
    sin sesiones (o un worktree, que tiene su propia ruta) da None."""
    if not cwd:
        return None
    d = os.path.join(PROJECTS, re.sub(r"[^A-Za-z0-9]", "-", os.path.abspath(cwd)))
    try:
        files = [(os.path.getmtime(f), f) for f in glob.glob(os.path.join(d, "*.jsonl"))]
    except OSError:
        return None
    if not files:
        return None
    tokens = context_of(path=max(files)[1])
    return {"tokens": tokens, "level": ctx_level(tokens), "limit": ctx_limit()} if tokens else None


def _last_turn(path, start):
    """El contexto del último turno del asistente (no de un subagente) desde `start` hasta el final."""
    with open(path, "rb") as f:
        f.seek(max(0, start))
        data = f.read()
    for raw in reversed(data.splitlines()):
        if b'"usage"' not in raw or b'"assistant"' not in raw:
            continue
        try:
            e = json.loads(raw)
        except ValueError:
            continue   # la primera línea del pedazo puede venir cortada
        m = e.get("message") or {}
        if e.get("type") != "assistant" or e.get("isSidechain") or m.get("model") == "<synthetic>" or not m.get("usage"):
            continue
        return context_tokens(m["usage"])
    return None


def ctx_level(tokens):
    """"high" desde el umbral, "warn" desde 3/4 del umbral (ctx_limits), "" por debajo o sin dato."""
    if not tokens:
        return ""
    warn, high = ctx_limits()
    return "high" if tokens >= high else "warn" if tokens >= warn else ""


def human_ctx(tokens):
    """412k (siempre en miles: es para comparar contra el umbral)."""
    return f"{round(tokens / 1000)}k" if tokens else ""


_ROOTS = {}


def repo_root(cwd):
    """La carpeta con .git (repo o worktree) que contiene a cwd; cwd mismo si no hay o ya no existe.
    Un chat que hizo cd a lib/ o herdr/mods contaba como los proyectos «lib» y «mods» en bk stats."""
    if cwd not in _ROOTS:
        d, root = cwd.rstrip("/") or "/", cwd
        while d and d != "/" and d != os.path.expanduser("~"):
            if os.path.exists(os.path.join(d, ".git")):
                root = d
                break
            d = os.path.dirname(d)
        _ROOTS[cwd] = root
    return _ROOTS[cwd]


def project_name(cwd):
    if not cwd:
        return "?"
    cwd = repo_root(cwd)
    base, parent = os.path.basename(cwd), os.path.basename(os.path.dirname(cwd))
    if parent.endswith("-wt"):  # worktree del kit: ../<repo>-wt/<n>
        return f"{parent[:-3]}#{base}"
    return base


def load_state(today):
    path = os.path.join(CACHE_DIR, f"usage-{today}.json")
    try:
        with open(path) as f:
            return path, json.load(f)
    except (OSError, ValueError):
        return path, {"offsets": {}, "msgs": {}}


def scan(state, day_start):
    """Lee lo nuevo de cada transcript tocado hoy. msgs[id] = [model, project, in, out, cw5, cw1h, cr]"""
    offsets, msgs = state["offsets"], state["msgs"]
    for path in glob.glob(os.path.join(PROJECTS, "**", "*.jsonl"), recursive=True):
        try:
            st = os.stat(path)
        except OSError:
            continue
        if st.st_mtime < day_start:
            continue
        off = offsets.get(path, 0)
        if st.st_size < off:  # archivo reescrito
            off = 0
        if st.st_size == off:
            continue
        with open(path, "rb") as f:
            f.seek(off)
            data = f.read()
        # Solo líneas completas; la última puede estar a medio escribir
        end = data.rfind(b"\n") + 1
        for raw in data[:end].splitlines():
            if b'"usage"' not in raw:
                continue
            try:
                e = json.loads(raw)
            except ValueError:
                continue
            m = e.get("message") or {}
            u = m.get("usage")
            mid = m.get("id")
            if not u or not mid or e.get("type") != "assistant":
                continue
            ts = e.get("timestamp", "")
            try:
                t = datetime.fromisoformat(ts.replace("Z", "+00:00")).timestamp()
            except ValueError:
                continue
            if t < day_start:
                continue
            model = m.get("model") or "?"
            if model == "<synthetic>":
                continue
            cc = u.get("cache_creation") or {}
            cw1h = cc.get("ephemeral_1h_input_tokens", 0) or 0
            cw = u.get("cache_creation_input_tokens", 0) or 0
            row = [model, project_name(e.get("cwd")), u.get("input_tokens", 0) or 0,
                   u.get("output_tokens", 0) or 0, max(cw - cw1h, 0), cw1h,
                   u.get("cache_read_input_tokens", 0) or 0]
            prev = msgs.get(mid)
            # Las líneas repetidas del mismo mensaje: quedarse con la de más output (la final)
            if prev is None or row[3] >= prev[3]:
                msgs[mid] = row
        offsets[path] = off + end


def summarize(msgs):
    """El resumen del estado de transcripts (la caché usage-<fecha>.json, que lee herdr_hub.py hasta #111)."""
    keys = ("in", "out", "cw5", "cw1h", "cr")
    return summarize_rows((model, proj, 1, dict(zip(keys, vals))) for model, proj, *vals in msgs.values())


def summarize_rows(rows):
    """El resumen del día a partir de filas (modelo, proyecto, mensajes, {in, out, cw5, cw1h, cr}): una por mensaje
    (la caché) o una por grupo (el store, lib/insights.py claude_groups)."""
    keys = ("in", "out", "cw5", "cw1h", "cr")
    total = dict.fromkeys(keys, 0)
    by_model, by_project = {}, {}
    total_cost, unpriced, messages = 0.0, set(), 0
    today = datetime.now().strftime("%Y-%m-%d")   # el estado es de hoy: todo se precia con la tarifa de hoy
    for model, proj, n, u in rows:
        c = cost(model, u, today)
        if c is None:
            unpriced.add(model)
        else:
            total_cost += c
        messages += n
        for k in keys:
            total[k] += u[k]
        for bucket, name in ((by_model, model), (by_project, proj)):
            b = bucket.setdefault(name, {"tokens": 0, "cost": None, "msgs": 0})   # None = N/D: nada con tarifa
            b["tokens"] += u["in"] + u["out"] + u["cw5"] + u["cw1h"]
            if c is not None:
                b["cost"] = (b["cost"] or 0.0) + c
            b["msgs"] += n
    return {
        "date": today,
        "messages": messages,
        # "tokens" = lo que se procesa nuevo: input + output + escritura de cache (sin lecturas de cache)
        "tokens": total["in"] + total["out"] + total["cw5"] + total["cw1h"],
        "breakdown": total,
        "cost_usd": round(total_cost, 2),
        "by_model": by_model,
        "by_project": by_project,
        "unpriced_models": sorted(unpriced),
    }


def summarize_store(readonly=False):
    """El resumen de hoy desde el store de Insights (ADR-004, decisión 1): el mismo que summarize(), sin releer los
    transcripts. No ingiere: de eso se ocupa quien lo pide (main, para una persona). readonly (el pie): solo lectura,
    sin esperar, y levanta si el store no existe, es de otro schema o no tiene eventos de hoy."""
    import insights as I
    import insights_store as S
    today = date.today()
    conn = S.connect_ro() if readonly else S.connect()
    try:
        groups = I.claude_groups(conn, today, today)
    finally:
        conn.close()
    if readonly and not groups:
        raise LookupError("el store no tiene eventos de hoy")
    by = {}
    for (_day, model, proj), g in groups.items():   # un solo día: se junta por (modelo, proyecto)
        row = by.setdefault((model, proj), dict.fromkeys(("n", "in", "out", "cw5", "cw1h", "cr"), 0))
        for k, v in g.items():
            row[k] += v
    return summarize_rows((model, proj, g["n"], {k: g[k] for k in ("in", "out", "cw5", "cw1h", "cr")})
                          for (model, proj), g in by.items())


def human(n):
    for unit, div in (("B", 1e9), ("M", 1e6), ("k", 1e3)):
        if n >= div:
            return f"{n / div:.1f}{unit}"
    return str(n)


def main():
    os.makedirs(CACHE_DIR, exist_ok=True)
    now = datetime.now()
    today = now.strftime("%Y-%m-%d")
    day_start = now.replace(hour=0, minute=0, second=0, microsecond=0).timestamp()

    # Un solo escaneo a la vez (el riel, bk monitor y bk tokens pueden coincidir)
    lock = os.path.join(CACHE_DIR, "usage.lock")
    for _ in range(100):
        try:
            os.mkdir(lock)
            break
        except FileExistsError:
            if time.time() - os.stat(lock).st_mtime > 120:
                os.rmdir(lock)
            time.sleep(0.1)
    try:
        path, state = load_state(today)
        scan(state, day_start)
        tmp = path + ".tmp"
        with open(tmp, "w") as f:
            json.dump(state, f)
        os.replace(tmp, path)
        # Borrar estados de días anteriores
        for old in glob.glob(os.path.join(CACHE_DIR, "usage-*.json")):
            if old != path:
                os.remove(old)
    finally:
        try:
            os.rmdir(lock)
        except OSError:
            pass

    # Los números salen del store (decisión 1 del ADR-004). Una persona (la tabla) ingiere antes; el pie, el riel y el
    # hub piden --json y leen lo que ya está: la ingesta no corre en ellos (decidido por @lautioliver, 2026-12-02).
    if "--json" not in sys.argv:
        import argparse
        import insights as I
        I.ingest_first(argparse.Namespace(no_ingest=False))
    if "--json" in sys.argv:
        import prices
        prices.READ_TIMEOUT = 0.5   # el pie no espera un store tomado: ni para los tokens ni para las tarifas
        try:
            s = summarize_store(readonly=True)
        except Exception:   # sin store, vacío, tomado, de otro schema o roto: el pie no espera y sigue con la caché
            s = summarize(state["msgs"])
    else:
        s = summarize_store()
    if "--json" in sys.argv:
        json.dump(s, sys.stdout)
        return

    b = s["breakdown"]
    print(f"Hoy ({s['date']}): {human(s['tokens'])} tokens · ${s['cost_usd']:.2f} ≈ API "
          f"({s['messages']} respuestas)")
    print(f"  input {human(b['in'])} · output {human(b['out'])} · cache escrito "
          f"{human(b['cw5'] + b['cw1h'])} · cache leído {human(b['cr'])}")
    for title, bucket in (("Por modelo", s["by_model"]), ("Por proyecto", s["by_project"])):
        print(f"\n{title}:")
        for name, v in sorted(bucket.items(), key=lambda kv: -(kv[1]["cost"] or 0.0)):
            money = "N/D" if v["cost"] is None else f"${v['cost']:.2f}"
            print(f"  {name:<40} {human(v['tokens']):>8}  {money:>9}  {v['msgs']:>5} resp")
    if s["unpriced_models"]:
        print(f"\nSin tarifa (N/D, no suman al costo): {', '.join(s['unpriced_models'])}")


if __name__ == "__main__":
    main()
