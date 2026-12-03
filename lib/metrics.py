#!/usr/bin/env python3
"""Piezas de `bk metrics` que no salen del store: los PRs de GitHub, los desvíos y las lecciones.

`bk metrics` es el alias de `bk insights efficiency --unit pr` (lib/insights_efficiency.py, #128): los tokens y el costo
salen del store de consumo (lib/insights.py) y ya no de los transcripts. Acá quedan las funciones que ese reporte reusa:

  gh_prs        PRs del remoto de cada repo con sus reviews (`gh pr list`, caché de 30 min en ~/.cache/bk/metrics.json)
  load_events   eventos de `bk learn` (vault agents/data/events-*.jsonl): los desvíos
  load_lessons  lecciones aceptadas (vault agents/lessons)
  lessons_effect  PRs empezados antes y después de aceptar cada lección
  repo_of, slug_of, BRANCH  la raíz del repo de un cwd, su owner/repo de GitHub y la regla de rama <algo>/N-…

Cache: ~/.cache/bk/metrics.json (borrarlo va con #111)
"""
import glob
import json
import os
import re
import subprocess
import sys
import time
from collections import defaultdict

sys.path.insert(0, os.path.dirname(os.path.abspath(__file__)))
CACHE = os.path.expanduser("~/.cache/bk/metrics.json")
VAULT = os.path.expanduser(os.environ.get("BK_VAULT", "~/Documents/Obsidian Vault")) + "/agents"
BRANCH = re.compile(r"^[^/]+/(\d+)(?:[-_]|$)")
GH_TTL = 1800


def load_cache():
    try:
        with open(CACHE) as f:
            c = json.load(f)
            if c.get("v") == 1:
                return c
    except (OSError, ValueError):
        pass
    return {"v": 1, "gh": {}}


def save_cache(c):
    c.pop("files", None)   # lo que guardaba de los transcripts (#128): ya no se lee
    os.makedirs(os.path.dirname(CACHE), exist_ok=True)
    tmp = CACHE + ".tmp"
    with open(tmp, "w") as f:
        json.dump(c, f)
    os.replace(tmp, CACHE)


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


def gh_prs(slug, cache, refresh=False):
    hit = cache["gh"].get(slug)
    fresh = hit and all("blockers" in p for p in hit["prs"])  # cache de antes de contar bloqueantes: se rehace
    if fresh and not refresh and time.time() - hit["t"] < GH_TTL:
        return hit["prs"]
    try:
        out = subprocess.run(["gh", "pr", "list", "--repo", slug, "--state", "all", "--limit", "200",
                              "--json", "number,title,headRefName,state,createdAt,mergedAt,closingIssuesReferences,reviews"],
                             capture_output=True, text=True, timeout=60)
        raw = json.loads(out.stdout or "[]")
    except (OSError, ValueError, subprocess.SubprocessError):
        return hit["prs"] if hit else []
    prs = [{"n": p["number"], "title": p["title"], "branch": p["headRefName"], "state": p["state"],
            "created": p["createdAt"], "merged": p.get("mergedAt"),
            "issues": [i["number"] for i in p.get("closingIssuesReferences") or []],
            "reviews": len([r for r in p.get("reviews") or [] if r.get("state") != "PENDING"]),
            # uno por review (ronda), en orden; None = el cuerpo no habla de bloqueantes
            "blockers": [review_blockers(r.get("body")) for r in p.get("reviews") or [] if r.get("state") != "PENDING"]}
           for p in raw]
    cache["gh"][slug] = {"t": time.time(), "prs": prs}
    return prs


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
