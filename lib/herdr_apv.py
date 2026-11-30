#!/usr/bin/env python3
"""El árbol del APV (alt+v, herdr/mods/hub/apv.js): las sesiones con lease del supervisor y lo que pasa entre ellas.

  herdr_apv.py           el árbol de esta máquina, en JSON
  herdr_apv.py --demo    la escena de ejemplo (la épica #34 a mitad de camino), para ver el panel sin leases reales
  herdr_apv.py --key <terminal> <n>   elige la opción n de la pregunta que esa terminal muestra (la vuelve a leer antes)
  herdr_apv.py --reconcile            bk supervisor reconcile, con el resultado en una línea

Solo entran las sesiones con lease (ADR-003): cada plan vigente del supervisor y sus asignaciones. Columnas:
0 vos, 1 supervisor, 2 plan, 3 implementadores, 4 lo demás (revisión, documentación, lectura). El supervisor
todavía no anota qué orquestador pidió cada plan: hasta que lo haga, la columna 2 es el plan (run_id).

Lo que dice cada línea sale de una fuente con nombre: los códigos cerrados del supervisor (events.jsonl y las horas
del lease en state.json; nunca texto libre, ADR-003 §4) y, de la sesión enlazada al lease, el estado que anota el
hook (te pregunta, pide permiso). La pregunta o el permiso que una sesión te pide se leen de su pantalla (hc read)
en el momento y solo viajan al panel: no se guardan en ningún archivo (ADR-002 §5, ADR-003). Sin --key ni
--reconcile solo lee.
"""
import re
import json
import os
import subprocess
import sys
import time
from datetime import datetime

sys.path.insert(0, os.path.dirname(os.path.abspath(__file__)))
import supervisor as SV  # noqa: E402
import agents as A  # noqa: E402
import herdr_hub as HUB  # noqa: E402

RECENT = 30 * 60          # un plan cerrado o un lease terminado se ve media hora más
HISTORY = 12              # eventos por caja
IMPLEMENTERS = ("implementer", "implementer-light")

PLAN_EVENT = {   # kind del bus → lo que dice la línea (código cerrado, en palabras)
    "plan.proposed": "plan propuesto", "plan.approved": "aprobaste el plan", "plan.queued": "en cola, sin slot",
    "plan.reserved": "reservó issue y slots", "plan.cancelled": "plan cancelado", "plan.closed": "plan cerrado",
    "lease.started": "arrancó un lease", "lease.stale": "un lease sin latido", "lease.recovered": "un lease volvió",
    "lease.completed": "terminó un lease", "lease.released": "se liberó un lease",
}
LEASE_STATE = {"reserved": "idle", "running": "working", "stale": "stale", "completed": "done", "released": "done"}
LEASE_LINE = {"reserved": "reservado, sin arrancar", "running": "trabajando", "stale": "sin latido",
              "completed": "terminó", "released": "liberado"}
WAIT = {"question": "te pregunta", "permission": "pide permiso"}
DOING = {   # la última herramienta que anotó el hook → qué está haciendo, en palabras
    "Read": "leyendo", "Grep": "buscando en el código", "Glob": "buscando en el código", "Edit": "editando",
    "Write": "editando", "MultiEdit": "editando", "NotebookEdit": "editando", "Bash": "corriendo comandos",
    "Agent": "con subagentes", "Task": "con subagentes", "WebSearch": "buscando en la web", "WebFetch": "leyendo la web",
    "Skill": "siguiendo una skill", "AskUserQuestion": "te pregunta",
}
OPTION = re.compile(r"^\s*(?:❯\s*)?(\d+)\.\s+(.+?)\s*$")
RULE = re.compile(r"^\s*[─━]{8,}\s*$")
TABS = re.compile(r"[☐✔☒]")
FREE = ("Type something.", "Chat about this")   # opciones que piden escribir: se contestan en la terminal


def screen(pane):
    """La pantalla de la terminal (hc read), sin colores; "" si Herdr no responde."""
    if not pane:
        return ""
    return re.sub(r"\x1b\[[0-9;?]*[A-Za-z]", "", A.sh(A.HC, "read", pane, timeout=3)).replace("\r", "")


def parse_question(text):
    """La pregunta que Claude Code muestra abajo de todo (AskUserQuestion), o None.
    {"tabs": ["Permisos", …], "question": "…", "options": [{"n", "label", "desc", "free"}], "multi": bool}"""
    lines = text.split("\n")
    foot = max((i for i, l in enumerate(lines) if "Enter to select" in l), default=None)
    if foot is None:
        return parse_review(lines)
    first = None
    options = []
    for i in range(foot - 1, -1, -1):          # de abajo hacia arriba: las opciones, hasta el texto de la pregunta
        line = lines[i]
        if line.lstrip().startswith("│") or ("☐" in line or "✔" in line or "☒" in line) and "Submit" in line:
            break
        m = OPTION.match(line)
        if not m and options and line.strip() and not RULE.match(line) and not line.startswith("     "):
            break                              # algo que no es del menú: lo de más arriba es la conversación
        if m:
            first = i
            options.insert(0, {"n": int(m.group(1)), "label": m.group(2), "desc": "", "free": m.group(2) in FREE})
    if not options:
        return None
    for o in options:                          # la descripción: las líneas con sangría que siguen a la opción
        at = next(i for i in range(first, foot) if (OPTION.match(lines[i]) or [None, None])[1] == str(o["n"]))
        desc = []
        for line in lines[at + 1:foot]:
            if OPTION.match(line) or RULE.match(line) or not line.startswith("     "):
                break
            desc.append(line.strip())
        o["desc"] = " ".join(desc)
    q, i = [], first - 1
    while i >= 0 and not lines[i].strip() and first - i < 4:
        i -= 1
    while i >= 0 and lines[i].strip():                  # hasta la línea en blanco de abajo de las pestañas
        q.insert(0, lines[i].lstrip().lstrip("│").strip())   # larga: con marco │; corta: suelta
        i -= 1
    tabs = []
    for line in lines[max(0, i - 3):i + 1]:
        if "☐" in line or "✔" in line or "☒" in line:
            tabs = [t.strip() for t in re.split(r"[☐✔☒]", line.replace("←", "").replace("→", ""))[1:] if t.strip()]
    multi = any(re.match(r"^\[[ ✔x]\]", o["label"]) for o in options)
    return {"tabs": tabs, "question": " ".join(q), "options": options, "multi": multi}


def parse_review(lines):
    """La última pestaña de una pregunta de varias: «Review your answers» con lo elegido y 1. Submit / 2. Cancel.
    No tiene el pie «Enter to select». Devuelve la misma forma que parse_question, o None."""
    head = max((i for i, l in enumerate(lines) if l.strip() == "Review your answers"), default=None)
    if head is None:
        return None
    picked, options = [], []
    for line in lines[head + 1:]:
        s = line.strip()
        m = OPTION.match(line)
        if m:
            options.append({"n": int(m.group(1)), "label": m.group(2), "desc": "", "free": False})
        elif options and s:
            break                              # lo que sigue a las opciones ya no es de la pregunta
        elif s.startswith("●"):
            picked.append(s[1:].strip())
        elif s.startswith("→") and picked:
            picked[-1] += " → " + s[1:].strip()
    if not options or not any(o["label"] == "Submit answers" for o in options):
        return None
    tabs = []
    for line in lines[max(0, head - 3):head]:
        if TABS.search(line):
            tabs = [t.strip() for t in re.split(r"[☐✔☒]", line.replace("←", "").replace("→", ""))[1:] if t.strip()]
    return {"tabs": tabs, "question": "Revisá tus respuestas: " + " · ".join(picked), "options": options,
            "multi": False}


def parse_permission(text):
    """Lo que pide un permiso de Claude Code: las líneas entre la última raya y «Do you want…», o None."""
    lines = text.split("\n")
    ask = max((i for i, l in enumerate(lines) if re.search(r"Do you want to", l)), default=None)
    if ask is None:
        return None
    top = max((i for i in range(ask) if RULE.match(lines[i])), default=-1)
    body = [l.strip(" │") for l in lines[top + 1:ask] if l.strip(" │")]
    return {"text": "\n".join(body[:8]), "prompt": lines[ask].strip(" │")} if body else None


def parse(ts):
    try:
        return datetime.fromisoformat(ts.replace("Z", "+00:00")).timestamp()
    except (AttributeError, ValueError):
        return None


def hhmm(epoch):
    return time.strftime("%H:%M", time.localtime(epoch)) if epoch else ""


def ago(epoch, now):
    if not epoch:
        return ""
    m = int((now - epoch) // 60)
    return "recién" if m < 1 else f"hace {m} min" if m < 60 else f"hace {m // 60} h"


def short(run_id):
    return run_id.split("-", 1)[0]


def resource(a):
    return ("PR #" if a["resource_kind"] == "pr" else "#") + str(a["resource_number"])


def model(a):
    return a["model_id"].rsplit("/", 1)[-1]


def task_models(a):
    """La etiqueta de una tarea: su proveedor (que da el color) y «proveedor · modelo»."""
    return [{"provider": a["provider"], "text": f"{a['provider']} · {model(a)}"}]


def plan_models(assignments):
    """Las etiquetas de un plan: una por proveedor, con los modelos de sus tareas sin repetir y en orden."""
    by = {}
    for a in assignments:
        ms = by.setdefault(a["provider"], [])
        if model(a) not in ms:
            ms.append(model(a))
    return [{"provider": p, "text": " · ".join(ms)} for p, ms in by.items()]


def sessions_by_sid():
    out = {}
    for pane, st in A.local_states().items():
        if st.get("_sid"):
            out[st["_sid"]] = (pane, st)
    return out


def pr_status(nodes, assignments):
    """Le pone a cada caja de tarea su PR y el CI: {"n", "ci": ok | fail | pending | none}. El de un revisor es el PR
    que revisa; el de un implementador, el PR abierto que cierra su issue (lo que dice GitHub o la rama
    claude/<issue>-…, herdr_hub.pr_links). Un gh pr list por repo, guardado TTL segundos (herdr_hub.cached); sin
    red, sin gh o sin el worktree, la caja queda sin PR."""
    by_slug = {}
    for n, a in zip(nodes, assignments):
        slug = A.repo_of(a["worktree"])        # "" si el worktree ya no está o no es de GitHub
        if slug:
            by_slug.setdefault(slug, []).append((n, a))
    for slug, pairs in by_slug.items():
        try:
            prs, _ = HUB.cached(f"apv-prs-{slug}", lambda: HUB.gh_json(  # noqa: B023 (se llama acá mismo)
                slug, "pr", "list", "--state", "open", "--limit", "100", "--json",
                "number,headRefName,closingIssuesReferences,statusCheckRollup"))
        except HUB.Fail:
            continue
        by_n = {p["number"]: p for p in prs if isinstance(p.get("number"), int)}
        links = HUB.pr_links(prs, slug)
        for n, a in pairs:
            num = a["resource_number"] if a["resource_kind"] == "pr" else links.get(a["resource_number"])
            if num in by_n:
                n["pr"] = {"n": num, "ci": HUB.ci_of(by_n[num].get("statusCheckRollup"))}


def hang_reviewers(tasks):
    """El revisor cuelga de la tarea que abrió el PR que revisa, aunque sea de otro plan. Si ninguna tarea del
    árbol lo abrió (o sin red no se sabe), sigue colgando de su plan. El PR se identifica por repo y número: el
    #70 de un repo no es el #70 de otro."""
    by_pr = {(A.repo_of(a["worktree"]), n["pr"]["n"]): n["id"] for n, a in tasks if a["role"] in IMPLEMENTERS and n.get("pr")}
    for n, a in tasks:
        if a["role"] in IMPLEMENTERS or a["resource_kind"] != "pr":
            continue
        parent = by_pr.get((A.repo_of(a["worktree"]), a["resource_number"]))
        if parent:
            n["parent"] = parent


def lease_history(lease):
    rows = []
    for field, code, tone in (("started_at", "lease_started", "hot"), ("stale_at", "lease_stale", "warn"),
                              ("ended_at", "lease_" + lease["status"], "hot")):
        at = parse(lease.get(field) or "")
        if at and not (field == "ended_at" and lease["status"] not in SV.LEASE_TERMINAL):
            rows.append({"t": at, "text": code, "source": "state.json", "tone": tone})
    beat = parse(lease.get("last_heartbeat_at") or "")
    if beat:
        rows.append({"t": beat, "text": "último latido", "source": "state.json", "tone": ""})
    return rows


def snapshot(now=None):
    now = now or time.time()
    try:
        state = SV.read_state()
        events = list(SV.event_rows())
        error = None
    except ValueError as e:      # un estado o un bus roto no tira el panel: lo dice
        state, events, error = SV.empty_state(), [], str(e)
    by_sid = sessions_by_sid()
    nodes, asks = [], 0
    by_run, tasks = {}, []
    for ev in events:
        by_run.setdefault(ev["run_id"], []).append(ev)

    def keep(record):
        if record["status"] not in SV.PLAN_TERMINAL:
            return True
        closed = parse(record.get("closed_at") or "")
        return bool(closed) and now - closed < RECENT and record["status"] == "closed"

    plans = [r for r in state["plans"] if keep(r)]
    used = SV.reserved_implementers(state) if plans else 0
    queued = sum(1 for r in plans if r["status"] == "queued")
    for record in plans:
        plan = record["plan"]
        rid = plan["run_id"]
        evs = sorted(by_run.get(rid, []), key=lambda e: e["ts"])
        last = evs[-1] if evs else None
        pstate = {"pending": "ask", "queued": "idle", "reserved": "working", "closed": "done"}.get(record["status"], "idle")
        nums = " ".join(resource(a) for a in plan["assignments"])
        nodes.append({
            "id": "plan-" + rid, "parent": "sup", "col": 2, "state": pstate, "title": "Plan", "small": "",
            "models": plan_models(plan["assignments"]),
            "line": {"pending": "espera tu bk approve", "queued": "en cola · " + nums}.get(record["status"], nums),
            "role": "plan del supervisor", "meta": [rid, f"{len(plan['assignments'])} asignaciones · {record['status']}"],
            "edge": {"text": f"{hhmm(parse(last['ts']))} {PLAN_EVENT[last['kind']]}" if last else record["status"],
                     "tone": "ask" if record["status"] == "pending" else ""},
            "history": [{"at": hhmm(parse(e["ts"])), "text": f"{e['kind']} · {e['reason_code']}", "source": "events.jsonl",
                         "tone": "warn" if e["kind"] == "lease.stale" else "hot"} for e in reversed(evs)][:HISTORY],
        })
        if record["status"] == "pending":
            asks += 1
        for a in plan["assignments"]:
            lease = (record.get("leases") or {}).get(a["lease_id"])
            if not lease or lease["status"] == "cancelled":
                continue          # solo las sesiones con lease
            ended = parse(lease.get("ended_at") or "")
            if ended and now - ended >= RECENT:
                continue
            st, line, tone = LEASE_STATE[lease["status"]], LEASE_LINE[lease["status"]], ""
            pane, hook = by_sid.get(lease.get("session_id") or "", (None, {}))
            hist = lease_history(lease)
            ask, since = None, None
            if lease["status"] == "running" and hook.get("state") == "waiting":
                why = WAIT.get(hook.get("wait"), "te espera")
                st, line, tone = "ask", "? " + why, "ask"
                asks += 1
                at = hook.get("ts")
                since = at if isinstance(at, (int, float)) else now
                hist.append({"t": since, "text": why, "source": "hook · agent_state", "tone": "ask"})
                text = screen(pane)
                if hook.get("wait") == "question":
                    ask = {"kind": "question", **(parse_question(text) or {"question": "", "options": [], "tabs": [], "multi": False})}
                else:
                    ask = {"kind": "permission", **(parse_permission(text) or {"text": "", "prompt": ""})}
            elif lease["status"] == "running" and hook.get("state") in ("working", "background"):
                at = hook.get("ts")
                doing = DOING.get(hook.get("tool") or "", "trabajando")
                line = doing + (f" · {ago(at, now)}" if isinstance(at, (int, float)) else "")
            elif lease["status"] == "stale":
                line, tone = "sin latido " + ago(parse(lease.get("last_heartbeat_at") or ""), now).replace("hace ", ""), "warn"
            beat = parse(lease.get("last_heartbeat_at") or "")
            first = max(hist, key=lambda h: h["t"]) if hist else None
            nodes.append({
                "id": "lease-" + a["lease_id"], "parent": "plan-" + rid, "col": 3 if a["role"] in IMPLEMENTERS else 4,
                "state": st, "title": resource(a), "small": "", "models": task_models(a), "line": line, "pane": pane,
                "role": a["role"] + ("" if a["role"] in IMPLEMENTERS else " · sin slot"),
                "meta": [f"{a['provider']} · {a['model_id']} · {a['harness']}", f"lease {lease['status']}",
                         ("latido " + ago(beat, now)) if beat else "sin latido todavía", a["worktree"]],
                "edge": {"text": f"{hhmm(first['t'])} {first['text']}" if first else "lease reservado", "tone": tone},
                "ask": ask, "since": since,
                "history": [{**h, "at": hhmm(h["t"])} for h in sorted(hist, key=lambda h: -h["t"])][:HISTORY],
            })
            tasks.append((nodes[-1], a))
    if tasks:
        pr_status(*zip(*tasks))
        hang_reviewers(tasks)
    sup_line = f"{used}/{SV.MAX_IMPLEMENTERS} slots" + (f" · cola {queued}" if queued else "")
    head = [
        {"id": "you", "parent": None, "col": 0, "state": "human", "title": "Vos", "small": "",
         "line": (f"{asks} te espera{'n' if asks > 1 else ''}" if asks else "nada te espera"), "role": "persona",
         "meta": ["bk say y bk approve, desde tu terminal"], "history": []},
        {"id": "sup", "parent": "you", "col": 1, "state": "idle", "title": "Supervisor", "small": "",
         "line": sup_line, "role": "supervisor", "meta": [SV.STATE, sup_line],
         "edge": {"text": "sin planes" if not plans else f"{len(plans)} plan{'es' if len(plans) > 1 else ''}", "tone": ""},
         "history": [{"at": hhmm(parse(e["ts"])), "text": f"{e['kind']} · {short(e['run_id'])}", "source": "events.jsonl",
                      "tone": "warn" if e["kind"] == "lease.stale" else "hot"} for e in reversed(events)][:HISTORY]},
    ]
    return {"demo": False, "error": error, "slots": [used, SV.MAX_IMPLEMENTERS], "queued": queued,
            "nodes": head + nodes, "waiting": waiting(nodes)}


def waiting(nodes):
    """Lo que te espera, primero lo que más tiempo lleva: preguntas y permisos, planes por aprobar, sin latido."""
    rank = lambda n: (0 if n.get("ask") else 1 if n["state"] == "ask" else 2, n.get("since") or 0)  # noqa: E731
    return [n["id"] for n in sorted((n for n in nodes if n["state"] in ("ask", "stale")), key=rank)]


def key(pane, n):
    """Elige la opción n de la pregunta que muestra la terminal. Vuelve a leer la pantalla justo antes: si la pregunta
    ya no está, la opción no existe o pide escribir, no manda nada."""
    if not re.fullmatch(r"[1-9]", n):
        return {"ok": False, "error": "la opción es un número del 1 al 9"}
    q = parse_question(screen(pane))
    if not q:
        return {"ok": False, "error": "esa terminal ya no muestra una pregunta"}
    opt = next((o for o in q["options"] if o["n"] == int(n)), None)
    if not opt or opt["free"] or q["multi"]:
        return {"ok": False, "error": "esa opción se contesta en la terminal"}
    try:
        r = subprocess.run([A.HC, "keys", pane, n], capture_output=True, text=True, timeout=5)
    except (OSError, subprocess.SubprocessError) as e:
        return {"ok": False, "error": f"hc keys: {e}"}
    if r.returncode:
        return {"ok": False, "error": (r.stderr or r.stdout).strip().splitlines()[-1:] or "hc keys falló"}
    return {"ok": True, "chose": opt["label"]}


def reconcile():
    try:
        r = SV.reconcile()
    except (ValueError, OSError, subprocess.SubprocessError) as e:
        return {"ok": False, "error": str(e)}
    parts = [f"{len(r[k])} {w}" for k, w in (("stale", "sin latido"), ("released", "liberados"),
                                              ("needs_human", "te necesitan")) if r[k]]
    return {"ok": True, "text": "reconcile: " + (", ".join(parts) if parts else "nada que cambiar")}


def demo(now=None):
    """La escena de los bocetos: la épica #34 a mitad de camino. Horas relativas a ahora."""
    now = now or time.time()
    at = lambda m: hhmm(now - m * 60)  # noqa: E731
    ev = lambda m, text, source, tone="": {"at": at(m), "text": text, "source": source, "tone": tone}  # noqa: E731
    nodes = [
        {"id": "you", "parent": None, "col": 0, "state": "human", "title": "Vos", "small": "", "line": "1 te espera",
         "role": "persona", "meta": ["bk say y bk approve, desde tu terminal"],
         "history": [ev(9, "#41 te pregunta", "hook · agent_state", "ask"), ev(14, "bk approve p-0412", "events.jsonl · plan.approved", "hot")]},
        {"id": "sup", "parent": "you", "col": 1, "state": "idle", "title": "Supervisor", "small": "", "models": [{"provider": "codex", "text": "codex · gpt-5.5"}],
         "line": "3/3 slots · cola 1", "role": "supervisor", "meta": ["codex · gpt-5.5", "3/3 slots · revisión 1/1 · cola #40"],
         "edge": {"text": f"{at(14)} aprobaste el plan", "tone": ""},
         "history": [ev(2, "lease.started · revisor #66", "events.jsonl", "hot"), ev(4, "lease.stale · heartbeat_timeout", "events.jsonl", "warn"),
                     ev(12, "lease.started · #41", "events.jsonl", "hot"), ev(13, "lease.started · #38 #39", "events.jsonl", "hot"),
                     ev(14, "plan.approved · human_approved", "events.jsonl", "hot")]},
        {"id": "opus", "parent": "sup", "col": 2, "state": "working", "title": "Orquestador", "small": "", "models": [{"provider": "claude", "text": "sonnet · haiku"}],
         "line": "#39 #41 · espera revisión", "role": "orquestador (con #41/#42; hoy, el plan)", "meta": ["claude · opus · sin slot", "plan p-0412"],
         "edge": {"text": f"{at(13)} reservó #39 #41", "tone": ""},
         "history": [ev(2, "lanzó el revisor a PR #66", "bk run", ""), ev(2, "#39: bk done pr 66", "task_events", "hot"),
                     ev(12, "bk run 41", "bk run", ""), ev(13, "bk run 39", "bk run", "")]},
        {"id": "agy", "parent": "sup", "col": 2, "state": "working", "title": "Orquestador", "small": "", "models": [{"provider": "agy", "text": "gemini"}],
         "line": "#38 · #40 en cola", "role": "orquestador (con #41/#42; hoy, el plan)", "meta": ["agy · neon · sin slot", "plan p-0413"],
         "edge": {"text": f"{at(13)} reservó #38", "tone": ""},
         "history": [ev(4, "lease.stale #38", "events.jsonl", "warn"), ev(13, "bk run 38", "bk run", "")]},
        {"id": "i39", "parent": "opus", "col": 3, "state": "done", "title": "#39", "small": "", "pr": {"n": 66, "ci": "pending"}, "models": [{"provider": "claude", "text": "claude · sonnet"}], "line": "✓ abrió PR #66",
         "role": "implementer · slot 1", "meta": ["claude · sonnet · claude-code", "lease completed", "adaptador de Claude Code"],
         "edge": {"text": f"{at(13)} bk run 39", "tone": ""},
         "history": [ev(2, "bk done pr 66", "task_events", "hot"), ev(3, "14 casos nuevos en test_supervisor.sh", "hook · agent_state"),
                     ev(13, "lease_started", "state.json", "hot")]},
        {"id": "i41", "parent": "opus", "col": 3, "state": "ask", "title": "#41", "small": "", "models": [{"provider": "claude", "text": "claude · haiku"}], "line": "? te pregunta",
         "since": now - 9 * 60,
         "ask": {"kind": "question", "tabs": [], "multi": False,
                 "question": "¿Enmiendo ADR-004 o abro un ADR nuevo para el freno del implementador?",
                 "options": [{"n": 1, "label": "Enmendar ADR-004 (Recomendado)", "desc": "Suma la sección D9; el resto queda igual", "free": False},
                             {"n": 2, "label": "ADR nuevo", "desc": "ADR-008, que referencia al 004", "free": False},
                             {"n": 3, "label": "Frenar y comentar en el issue", "desc": "", "free": False},
                             {"n": 4, "label": "Type something.", "desc": "", "free": True}]},
         "role": "implementer-light · slot 3", "meta": ["claude · haiku · claude-code", "lease running · latido recién", "enmiendas a ADR-004/005", "esperándote hace 9 min"],
         "edge": {"text": f"{at(9)} te pregunta", "tone": "ask"},
         "history": [ev(9, "te pregunta (el texto de la pregunta todavía no tiene fuente)", "hook · agent_state", "ask"),
                     ev(11, "leyendo docs/decisions/kit/ADR-004", "hook · agent_state"), ev(12, "lease_started", "state.json", "hot")]},
        {"id": "rev", "parent": "i39", "col": 4, "state": "working", "title": "Revisor", "small": "", "pr": {"n": 66, "ci": "pending"}, "models": [{"provider": "claude", "text": "claude · sonnet"}],
         "line": "leyendo · hace 1 min", "role": "reviewer · sin slot · 1 por PR", "meta": ["claude · sonnet · claude-code", "lease running"],
         "edge": {"text": f"{at(2)} PR #66 → revisor", "tone": "hot"},
         "history": [ev(1, "leyendo lib/supervisor.py", "hook · agent_state"), ev(2, "lease_started", "state.json", "hot")]},
        {"id": "i38", "parent": "agy", "col": 3, "state": "stale", "title": "#38", "small": "", "models": [{"provider": "agy", "text": "agy · gemini"}], "line": "sin latido 6 min",
         "role": "implementer · slot 2", "meta": ["agy · gemini · agy", "lease stale: retiene issue y slot", "bk supervisor reconcile"],
         "edge": {"text": f"{at(4)} lease_stale", "tone": "warn"},
         "history": [ev(4, "lease_stale · 5 min sin latido", "state.json", "warn"), ev(9, "último latido", "state.json"),
                     ev(13, "lease_started", "state.json", "hot")]},
    ]
    return {"demo": True, "error": None, "slots": [3, 3], "queued": 1, "nodes": nodes, "waiting": ["i41", "i38"]}


def main(argv):
    if argv[:1] == ["--key"] and len(argv) == 3:
        out = key(argv[1], argv[2])
    elif argv == ["--reconcile"]:
        out = reconcile()
    elif argv in ([], ["--demo"]):
        out = demo() if argv else snapshot()
    else:
        print("uso: bk _apv [--demo | --key <terminal> <n> | --reconcile]", file=sys.stderr)
        return 2
    print(json.dumps(out, ensure_ascii=False))
    return 0


if __name__ == "__main__":
    sys.exit(main(sys.argv[1:]))
