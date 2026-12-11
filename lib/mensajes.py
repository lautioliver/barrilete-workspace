#!/usr/bin/env python3
"""Los mensajes que se mandan los agentes con bk say (#145, #147): quién le escribió a quién, cuándo y qué.

Solo los de un agente que llegaron o se encolaron: los rechazados no se anotan, y los de una persona tampoco (ya
los ve en su terminal). Viven en ${XDG_STATE_HOME:-~/.local/state}/bk/mensajes.jsonl, una línea por mensaje, bajo
un flock; se guardan los últimos KEEP. Solo local: no se replica a otras máquinas ni se manda a ningún proveedor.

  mensajes.py add <de> <a> <terminal de destino> <sent|queued> <texto>
  mensajes.py list [n]          los últimos n (20), el más nuevo primero, en texto
  mensajes.py list --json [n]
Desde Python, recent() da el último de cada terminal en los últimos minutos (para la barra de Herdr).
"""
import fcntl
import json
import os
import sys
import time

KEEP = 500
TEXT_MAX = 200


def path():
    base = os.environ.get("XDG_STATE_HOME") or os.path.join(os.path.expanduser("~"), ".local", "state")
    return os.path.join(base, "bk", "mensajes.jsonl")


def _clean(s, n):
    """Una línea, sin caracteres de control (los de escape de la terminal tampoco), de a lo sumo n caracteres."""
    s = "".join(c if c.isprintable() else " " for c in str(s)).strip()
    return s if len(s) <= n else s[:n - 1] + "…"


def add(de, a, terminal, como, texto, now=None):
    if como not in ("sent", "queued"):
        raise ValueError(f"como: sent o queued, no {como!r}")
    item = {"ts": int(now if now is not None else time.time()), "from": _clean(de, 40), "to": _clean(a, 64),
            "terminal": _clean(terminal, 64), "how": como, "text": _clean(texto, TEXT_MAX)}
    p = path()
    os.makedirs(os.path.dirname(p), exist_ok=True)
    with open(p + ".lock", "a") as lock:
        fcntl.flock(lock, fcntl.LOCK_EX)
        lines = _lines(p)
        lines.append(json.dumps(item, ensure_ascii=False))
        lines = lines[-KEEP:]
        tmp = f"{p}.{os.getpid()}.tmp"
        with open(tmp, "w", encoding="utf-8") as f:
            f.write("\n".join(lines) + "\n")
        os.replace(tmp, p)
    return item


def _lines(p):
    try:
        with open(p, encoding="utf-8") as f:
            return [ln.rstrip("\n") for ln in f if ln.strip()]
    except OSError:
        return []


def items():
    """Los mensajes, del más viejo al más nuevo; una línea rota se saltea."""
    out = []
    for ln in _lines(path()):
        try:
            d = json.loads(ln)
        except ValueError:
            continue
        if isinstance(d, dict) and isinstance(d.get("ts"), int):
            out.append(d)
    return out


def recent(minutes=10, now=None):
    """El último mensaje de cada terminal de destino en los últimos minutos: {terminal: {from, ago_min, text, how}}."""
    now = now if now is not None else time.time()
    out = {}
    for d in items():
        age = now - d["ts"]
        if 0 <= age <= minutes * 60 and d.get("terminal"):
            out[d["terminal"]] = {"from": d.get("from", ""), "ago_min": int(age // 60), "text": d.get("text", ""),
                                  "how": d.get("how", "")}
    return out


def ago(sec):
    sec = max(0, int(sec))
    if sec < 60:
        return "ahora"
    if sec < 3600:
        return f"hace {sec // 60}m"
    if sec < 86400:
        return f"hace {sec // 3600}h"
    return f"hace {sec // 86400}d"


def main(argv):
    if argv[1:2] == ["add"] and len(argv) == 7:
        try:
            add(*argv[2:7])
        except (ValueError, OSError) as e:
            print(f"mensajes: {e}", file=sys.stderr)
            return 1
        return 0
    if argv[1:2] == ["list"]:
        rest = argv[2:]
        as_json = "--json" in rest
        rest = [a for a in rest if a != "--json"]
        n = int(rest[0]) if rest and rest[0].isdigit() else 20
        last = list(reversed(items()))[:n]
        if as_json:
            print(json.dumps({"items": last}, ensure_ascii=False))
            return 0
        if not last:
            print("Ningún agente le escribió a otra sesión todavía (bk say desde un agente, #145).")
            return 0
        now = time.time()
        for d in last:
            queued = "  (encolado)" if d.get("how") == "queued" else ""
            print(f"{ago(now - d['ts']):>9}  {d.get('from', '?')} → {d.get('to', '?')}{queued}  {d.get('text', '')}")
        return 0
    print(__doc__.split("\n\n", 1)[1].split("Desde Python")[0].rstrip(), file=sys.stderr)
    return 2


if __name__ == "__main__":
    raise SystemExit(main(sys.argv))
