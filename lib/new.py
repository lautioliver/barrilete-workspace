#!/usr/bin/env python3
"""bk new: abrir un chat o un workspace sin acordarse del comando.

  ✿ Chat nuevo en <proyecto>     otro chat del proyecto de esta carpeta
  ✿ Chat en una rama aparte      en su propio worktree y rama (chat/<nombre>): varios cambios del mismo proyecto a la
                                 vez sin pisarse
  ✿ Chat sin proyecto            un claude en ~/.bk/chats, para preguntas sueltas
  ↪ Seguir desde abra            un chat nuevo con el resumen que dejó ese chat (bk chat --desde, lib/handoff.py)
  ─ Workspace de un proyecto     lo muestra en Orca
  / escribir una ruta

Teclas: ↑↓/jk elegir · enter · / ruta · esc cerrar.
"""
import curses, glob, os, re, subprocess, sys

sys.path.insert(0, os.path.dirname(os.path.realpath(__file__)))
import handoff
import gentle as G  # noqa: E402  (paleta del tema, una sola para todas las vistas)

BK = os.path.join(os.path.dirname(os.path.dirname(os.path.realpath(__file__))), "bin", "bk")
PROJECTS = os.path.expanduser("~/.claude/projects")
# Carpetas que no son un proyecto tuyo. BK_NEW_SKIP cambia la regla (los tests: sus repos viven en /tmp o /private)
SKIP = re.compile(os.environ.get("BK_NEW_SKIP") or r"/private/|/tmp/|scratch|/Library/|/\.cache/|-wt/")


def sh(*a):
    try:
        return subprocess.run(a, capture_output=True, text=True, timeout=4).stdout
    except Exception:
        return ""


def toplevel(path):
    top = sh("git", "-C", path, "rev-parse", "--show-toplevel").strip()
    return top or None


def recent_projects(limit=25):
    """Carpetas de las sesiones de Claude más recientes, llevadas a la raíz de su repo."""
    files = []
    for p in glob.glob(os.path.join(PROJECTS, "*", "*.jsonl")):
        try:
            files.append((os.path.getmtime(p), p))
        except OSError:
            pass
    seen, out = set(), []
    for _, p in sorted(files, reverse=True)[:200]:
        cwd = ""
        try:
            with open(p, encoding="utf-8", errors="replace") as f:
                for line in f:
                    m = re.search(r'"cwd":"((?:[^"\\]|\\.)*)"', line)
                    if m:
                        cwd = m.group(1)
                        break
        except OSError:
            continue
        if not cwd or SKIP.search(cwd + "/") or not os.path.isdir(cwd):
            continue
        top = toplevel(cwd) or cwd
        if top in seen or top == os.path.expanduser("~"):
            continue
        seen.add(top)
        out.append(top)
        if len(out) >= limit:
            break
    return out


def handoff_items():
    """Los resumenes listos para seguir en un chat nuevo, el más nuevo primero."""
    out = []
    for _, m in handoff.ready():
        where = m.get("session") or m["sid"][:8]
        name = f" «{m['name']}»" if m.get("name") else ""
        short = os.path.basename(m.get("cwd") or "")
        out.append(("desde", m["sid"], f"↪ Seguir desde {where}{name}" + (f" · {short}" if short else "")))
    return out


def build_items(here_proj, projs):
    """Las opciones del popup, en orden: [(tipo, ruta o sid, texto)]."""
    items = []
    if here_proj:
        items.append(("chat", here_proj, f"✿ Chat nuevo en {os.path.basename(here_proj)}"))
        if os.path.isdir(os.path.join(here_proj, ".git")):
            items.append(("branch", here_proj, f"✿ Chat en una rama aparte en {os.path.basename(here_proj)}"))
    items.append(("loose", "", "✿ Chat sin proyecto"))
    items += handoff_items()
    items += [("ws", p, p) for p in projs]
    return items


def ui(scr):
    curses.curs_set(0)
    curses.use_default_colors()
    A = G.curses_attrs()
    ROSE, PETAL, MUTED = A["rose"], A["petal"], A["muted"]
    here_proj = toplevel(os.environ.get("BK_PROJECT") or os.getcwd())
    projs = recent_projects()
    items = build_items(here_proj, projs)
    sel, typing, path = 0, False, ""
    naming = False  # escribiendo el nombre de la rama aparte
    while True:
        H, W = scr.getmaxyx()
        scr.erase()
        scr.addnstr(0, 1, "✿ Nuevo", W - 2, ROSE | curses.A_BOLD)
        y = 2
        top = max(0, sel - (H - 6))
        shown_header = False
        for i, (kind, p, label) in enumerate(items):
            if i < top:
                continue
            if y >= H - 2:
                break
            if kind == "ws" and not shown_header:
                scr.addnstr(y, 1, "─ Workspace de un proyecto", W - 2, MUTED)
                y += 1
                shown_header = True
                if y >= H - 2:
                    break
            attr = curses.A_REVERSE if i == sel and not typing else 0
            if kind in ("chat", "branch", "loose"):
                scr.addnstr(y, 2, label, W - 3, attr | ROSE | curses.A_BOLD)
            elif kind == "desde":
                scr.addnstr(y, 2, label, W - 3, attr | PETAL | curses.A_BOLD)
            else:
                name = os.path.basename(p)
                short = p.replace(os.path.expanduser("~"), "~")
                line = f"  {name:<22} {short}"
                scr.addnstr(y, 2, line, W - 3, attr)
            y += 1
        if typing:
            scr.addnstr(H - 2, 1, ("nombre del cambio › " if naming else "ruta › ") + path, W - 2, PETAL)
            hint = "enter abrir · esc volver"
        else:
            hint = "↑↓ elegir · enter abrir · / escribir una ruta · esc cerrar"
        scr.addnstr(H - 1, 1, hint, W - 2, MUTED)
        scr.refresh()
        k = scr.get_wch()
        if typing:
            if k == "\x1b":
                typing, naming, path = False, False, ""
            elif k in ("\n", curses.KEY_ENTER) and naming:
                if path.strip():
                    return ("branch", path.strip())
            elif k in ("\n", curses.KEY_ENTER):
                d = os.path.expanduser(path.strip())
                if os.path.isdir(d):
                    return ("ws", os.path.abspath(d))
            elif k in (curses.KEY_BACKSPACE, "\x7f", "\b"):
                path = path[:-1]
            elif isinstance(k, str) and k.isprintable():
                path += k
            continue
        if k in ("\x1b", "q"):
            return None
        if k in (curses.KEY_DOWN, "j"):
            sel = min(len(items) - 1, sel + 1)
        elif k in (curses.KEY_UP, "k"):
            sel = max(0, sel - 1)
        elif k == "/":
            typing = True
        elif k in ("\n", curses.KEY_ENTER) and items:
            kind, p, _ = items[sel]
            if kind == "branch":  # primero el nombre del cambio
                typing, naming, path = True, True, ""
                continue
            return (kind, p)


def main():
    choice = curses.wrapper(ui)
    if not choice:
        return
    kind, path = choice
    args = {"chat": ["chat"], "branch": ["chat", "--rama", path], "desde": ["chat", "--desde", path],
            "loose": ["chat", "--suelto"]}.get(kind) or ["ws", path]
    subprocess.run([BK] + args)


if __name__ == "__main__":
    main()
