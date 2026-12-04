#!/usr/bin/env python3
"""Piezas de `bk metrics` que no salen del store: los desvíos y las lecciones.

`bk metrics` es el alias de `bk insights efficiency --unit pr` (lib/insights_efficiency.py, #128): los tokens y el costo
salen del store de consumo (lib/insights.py) y ya no de los transcripts. Acá quedan las funciones que ese reporte reusa:

  load_events   eventos de `bk learn` (vault agents/data/events-*.jsonl): los desvíos
  load_lessons  lecciones aceptadas (vault agents/lessons)
  lessons_effect  PRs empezados antes y después de aceptar cada lección
  repo_of, slug_of, BRANCH  la raíz del repo de un cwd, su owner/repo de GitHub y la regla de rama <algo>/N-…

Sin caché en disco (#111) y sin `gh`: los PRs salen de `pr_outcomes`, que leen lib/insights.py y lib/insights_efficiency.py (#136).
"""
import glob
import json
import os
import re
import subprocess
import sys
from collections import defaultdict

sys.path.insert(0, os.path.dirname(os.path.abspath(__file__)))
VAULT = os.path.expanduser(os.environ.get("BK_VAULT", "~/Documents/Obsidian Vault")) + "/agents"
BRANCH = re.compile(r"^[^/]+/(\d+)(?:[-_]|$)")


def load_cache():
    """La memoria de una corrida (slug de cada carpeta, PRs de cada repo): nada se guarda en disco."""
    return {"v": 1, "gh": {}}


def repo_of(cwd):
    """Raíz del repo principal (los worktrees ../<repo>-wt/<n> y .worktrees/ cuentan como el repo)."""
    if not cwd:
        return None
    base, parent = os.path.basename(cwd), os.path.dirname(cwd)
    if os.path.basename(parent).endswith("-wt"):
        return os.path.join(os.path.dirname(parent), os.path.basename(parent)[:-3])
    m = re.match(r"(.*?)-wt-\d+$", cwd)
    if m:
        return m.group(1)
    if "/.worktrees/" in cwd:
        return cwd.split("/.worktrees/")[0]
    return cwd


def slug_of(path, cache):
    """owner/repo del remoto de GitHub (los workspaces de Orca tienen nombres de animales)."""
    sl = cache.setdefault("slug", {})
    if path not in sl:
        try:
            url = subprocess.run(["git", "-C", path, "remote", "get-url", "origin"],
                                 capture_output=True, text=True, timeout=5).stdout.strip()
        except (OSError, subprocess.SubprocessError):
            url = ""
        m = re.search(r"github\.com[:/]([^/]+/[^/]+?)(?:\.git)?$", url)
        sl[path] = m.group(1) if m else None
    return sl[path]


# Bloqueantes de una review: el mismo parser que usa bk learn (lib/deviations.py), así bk metrics,
# bk learn y bk learn effect cuentan igual.
from deviations import review_blockers  # noqa: E402,F401


def load_events():
    ev = defaultdict(list)
    for path in glob.glob(f"{VAULT}/data/events-*.jsonl"):
        with open(path, errors="replace") as f:
            for line in f:
                try:
                    e = json.loads(line)
                except ValueError:
                    continue
                ev[e.get("session", "")[:8]].append(e)
    return ev


def load_lessons():
    out = []
    for path in glob.glob(f"{VAULT}/lessons/*.md"):
        meta = {}
        with open(path, errors="replace") as f:
            txt = f.read()
        m = re.match(r"---\n(.*?)\n---", txt, re.S)
        for line in (m.group(1) if m else "").splitlines():
            k, _, v = line.partition(":")
            meta[k.strip()] = v.split("#")[0].strip().strip('"')
        if meta.get("status") == "accepted" and meta.get("accepted"):
            out.append({"name": os.path.basename(path)[:-3], "accepted": meta["accepted"]})
    return out


def lessons_effect(rows, lessons):
    """Por fecha de aceptación: promedio por PR antes y después (PRs empezados en cada lado)."""
    out = []
    for day in sorted({l["accepted"] for l in lessons}):
        names = [l["name"] for l in lessons if l["accepted"] == day]
        side = {"antes": [r for r in rows if r["start"][:10] < day],
                "después": [r for r in rows if r["start"][:10] >= day]}
        stat = {}
        for k, rs in side.items():
            n = len(rs) or 1
            known = [r["cost"] for r in rs if r["cost"] is not None]   # un PR sin tarifa no cuesta 0: queda afuera del promedio
            stat[k] = {"prs": len(rs), "sin_costo": len(rs) - len(known),
                       "rondas": round(sum(max(r["reviews"], r["rev_sessions"]) for r in rs) / n, 2),
                       "bloqueantes": round(sum(r["blockers"] for r in rs) / n, 2),
                       "desvíos": round(sum(r["deviations"] for r in rs) / n, 2),
                       "costo": round(sum(known) / len(known), 2) if known else None}   # sin ninguno con tarifa: N/D, no 0
        out.append({"day": day, "lessons": names, **stat})
    return out
