#!/usr/bin/env python3
"""Atribución de sesiones de BK Insights (ADR-004, #106): a qué tarea, rol, issue y PR pertenece cada sesión.

    bk insights attribute [--json]    recalcula el vínculo de cada sesión del store. A pedido, idempotente, con lock.

La tabla `attribution_links` guarda un vínculo por sesión: proyecto, tarea (kit/ADR-005), rol, issue, PR, `level`,
`method` y `evidence` (lo que lo sostiene). Todo lo que sale de acá es `inferred` o `unattributed`: `direct` queda
para cuando el hook anote el session_id (otro issue, ruta sensible). Fuentes, de más a menos fuertes:

  task-window  la carpeta de la sesión es el worktree de una tarea y la sesión cae entre su `created` y su `closed`
  command      el primer /implement-issue N o /review-pr N de la sesión
  branch       la rama <algo>/N-…

La ventana `created`–`closed` se exige solo en la vía worktree; comando y rama atribuyen sin mirar el horario, así que
un fix tardío en la rama del issue sigue contando para su PR (enmienda 2026-12-02 de ADR-004). Con dos o más tareas
que cubren la sesión (por ejemplo dos en el mismo worktree con horarios solapados) o con varias tareas del número
del comando o de la rama, la sesión queda `unattributed`: no se elige una ni se reparte. Los subagentes no tienen vínculo propio: sus eventos llevan el session_id de su sesión madre.

Recalcular no pierde historia: un vínculo que cambia marca el anterior con `superseded_at` y agrega el nuevo (hay
una sola fila vigente por sesión). Una sesión cuyo transcript ya se borró (Claude Code los borra a los 30 días)
conserva su último vínculo. Solo se lee la cabecera de cada transcript (carpeta, rama, primer comando) y de ahí
se guardan el número del comando y la rama, nunca el texto del prompt.
"""
import glob
import json
import os
import re
import sys
from datetime import datetime, timezone

HERE = os.path.dirname(os.path.realpath(__file__))
sys.path.insert(0, HERE)
import insights_store as S  # noqa: E402
import tasks as T  # noqa: E402
from metrics import BRANCH, repo_of  # noqa: E402  (las mismas reglas de rama y de repo que bk metrics)

CMD = re.compile(r"^\s*/(?:[\w-]+:)?(implement-issue|review-pr)\s+#?(\d+)")
CMD_TAG = re.compile(r"<command-name>/(implement-issue|review-pr)</command-name>.*?<command-args>#?(\d+)", re.S)
HEAD_LINES = 200   # la cabecera de un transcript: el primer mensaje de la persona viene antes
FIELDS = ("project", "task_id", "role", "issue", "pr", "level", "method", "evidence")


def _t(ts):
    try:
        t = datetime.fromisoformat(str(ts).replace("Z", "+00:00"))
    except ValueError:
        return None
    return t if t.tzinfo else t.replace(tzinfo=timezone.utc)


def _norm(path):
    return os.path.realpath(path) if path else None


def load_tasks():
    out = []
    for p in sorted(glob.glob(os.path.join(T.root(), "*", "*", "task.json"))):
        try:
            with open(p) as f:
                t = json.load(f)
        except (OSError, ValueError):
            continue
        if not isinstance(t, dict):
            continue
        start = _t(t.get("created"))
        if not t.get("worktree") or not start:
            continue
        ref = str(t.get("ref") or "")
        out.append({"id": os.path.basename(os.path.dirname(p)), "role": t.get("role"), "worktree": _norm(t["worktree"]),
                    "repo": _norm(t.get("repo")), "start": start, "end": _t(t.get("closed")),
                    "created": t.get("created"), "closed": t.get("closed"),
                    "issue": int(ref[1:]) if re.fullmatch(r"#\d+", ref) else None,
                    "pr": t["pr"] if isinstance(t.get("pr"), int) else None})
    return out


def session_heads(projects=None):
    """sessionId -> {cwd, branch, command: (nombre, número)}, leyendo solo la cabecera de cada transcript de sesión
    (los subagentes están en otra carpeta y no cuentan: heredan de su sesión)."""
    projects = projects or os.path.expanduser("~/.claude/projects")
    heads = {}
    for path in sorted(glob.glob(os.path.join(projects, "*", "*.jsonl"))):
        h = {"cwd": None, "branch": None, "command": None}
        sid = None
        try:
            with open(path, errors="replace") as f:
                for i, line in enumerate(f):
                    if i >= HEAD_LINES or h["command"]:
                        break
                    try:
                        e = json.loads(line)
                    except ValueError:
                        continue
                    if not isinstance(e, dict):
                        continue
                    sid = sid or e.get("sessionId")
                    h["cwd"] = h["cwd"] or e.get("cwd")
                    b = e.get("gitBranch")
                    if b and not h["branch"]:
                        h["branch"] = b
                    if e.get("type") == "user" and not e.get("isMeta") and not e.get("isSidechain"):
                        c = (e.get("message") or {}).get("content")
                        if isinstance(c, list):
                            c = " ".join(x.get("text", "") for x in c if isinstance(x, dict))
                        m = CMD.match(c or "") or CMD_TAG.search(c or "")
                        if m:
                            h["command"] = (m.group(1), int(m.group(2)))
        except OSError:
            continue
        if sid:
            heads[sid] = h
    return heads


def _within(task, lo, hi):   # la sesión [lo, hi] toca la ventana de la tarea
    return lo <= (task["end"] or datetime.max.replace(tzinfo=timezone.utc)) and hi >= task["start"]


def _window(task):
    return f"{task['created']}–{task['closed'] or 'abierta'}"


def _same_repo(task, cwd):
    """La sesión es de la carpeta del repo de la tarea (o de uno de sus worktrees); sin repo en la tarea no se filtra."""
    if not task["repo"] or not cwd:
        return True
    return (cwd == task["repo"] or cwd.startswith(task["repo"] + os.sep)
            or _norm(repo_of(cwd)) == task["repo"])


def classify(head, lo, hi, tasks):
    """El vínculo de una sesión: (task, role, issue, pr, level, method, evidence)."""
    unattributed = lambda method, ev: (None, None, None, None, "unattributed", method, ev)  # noqa: E731
    cwd = _norm(head["cwd"]) if head else None
    if cwd:
        covering = [t for t in tasks if (cwd == t["worktree"] or cwd.startswith(t["worktree"] + os.sep)) and _within(t, lo, hi)]
        if len(covering) == 1:
            t = covering[0]
            return (t["id"], t["role"], t["issue"], t["pr"], "inferred", "task-window",
                    f"tarea {t['id']} (worktree {t['worktree']}, {_window(t)}) cubre la sesión en {cwd}")
        if covering:
            return unattributed("ambiguous", f"{len(covering)} tareas en {cwd} cubren la sesión: "
                                + ", ".join(t["id"] for t in covering))
    method = number = role = None
    if head and head["command"]:
        name, number = head["command"]
        method, role, evidence = "command", ("review" if name == "review-pr" else "implement"), f"primer /{name} {number}"
        key = "pr" if name == "review-pr" else "issue"
    elif head and head["branch"] and BRANCH.match(head["branch"]):
        number = int(BRANCH.match(head["branch"]).group(1))
        method, evidence, key = "branch", f"rama {head['branch']}", "issue"
    if not method:
        return unattributed("none", "sin tarea, comando ni rama que la sostengan")
    related = [t for t in tasks if t[key] == number and _same_repo(t, cwd)]
    if related:   # hay una tarea de ese número: comando y rama atribuyen sin mirar el horario (decisión 2026-12-02)
        if len(related) > 1:
            return unattributed("ambiguous", f"{evidence}, y hay varias tareas de ese número: " + ", ".join(t["id"] for t in related))
        t = related[0]
        # por comando el rol sale del comando; por rama, de la tarea
        return (t["id"], role if method == "command" else t["role"], t["issue"] if t["issue"] is not None else (number if key == "issue" else None),
                t["pr"] if t["pr"] is not None else (number if key == "pr" else None),
                "inferred", method, f"{evidence}; tarea {t['id']} ({_window(t)})")
    return (None, role, number if key == "issue" else None, number if key == "pr" else None, "inferred", method, evidence)


def attribute(conn, projects=None):
    """Recalcula el vínculo de cada sesión con eventos. Devuelve {sessions, changed, levels}."""
    tasks = load_tasks()
    heads = session_heads(projects)
    sessions = conn.execute("SELECT session_id, MIN(occurred_at), MAX(occurred_at), MIN(project) FROM usage_events "
                            "WHERE session_id IS NOT NULL GROUP BY session_id").fetchall()
    current = {r[0]: r[1:] for r in conn.execute(
        f"SELECT session_id, {', '.join(FIELDS)} FROM attribution_links WHERE superseded_at IS NULL")}
    changed = 0
    for sid, first, last, project in sessions:
        head = heads.get(sid)
        if head is None and sid in current:
            continue   # el transcript ya no está: queda el último vínculo
        lo, hi = _t(first), _t(last)
        if head is None or not lo or not hi:
            link = (None, None, None, None, "unattributed", "none", "sin transcript ni horario con que atribuirla")
        else:
            link = classify(head, lo, hi, tasks)
        row = (project,) + link
        if current.get(sid) == row:
            continue
        with conn:
            conn.execute("UPDATE attribution_links SET superseded_at = ? WHERE session_id = ? AND superseded_at IS NULL",
                         (S._now(), sid))
            conn.execute(f"INSERT INTO attribution_links (session_id, {', '.join(FIELDS)}, ts) VALUES (?{', ?' * len(FIELDS)}, ?)",
                         (sid,) + row + (S._now(),))
        changed += 1
    levels = dict(conn.execute("SELECT level, COUNT(*) FROM attribution_links WHERE superseded_at IS NULL GROUP BY level"))
    return {"sessions": len(sessions), "changed": changed, "levels": levels}


def run(conn):
    res = attribute(conn)
    lv = res["levels"]
    text = (f"✿ insights: {res['sessions']} sesiones, {res['changed']} vínculos nuevos · inferred {lv.get('inferred', 0)} · "
            f"direct {lv.get('direct', 0)} · unattributed {lv.get('unattributed', 0)}")
    return res, text
