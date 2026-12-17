#!/usr/bin/env python3
"""bk s: selector de sesiones de Claude Code.

Arriba, las sesiones abiertas (con su estado): Enter muestra su terminal en Orca.
Abajo, las recientes de todas las carpetas (~/.claude/projects): Enter la retoma con `claude --resume` en un chat
más de su proyecto (bk chat).

Con ↪ en lugar del ●: ese chat dejó el resumen para seguir en uno nuevo (lib/handoff.py). También en recientes,
si ya se cerró: bk chat --desde o «Seguir desde» en bk new lo toma.

Teclas: ↑↓/jk moverse · / buscar · enter abrir · r recargar · q/esc salir. Para cerrar una: bk stop <agente>, o su
pestaña en Orca.
"""
import curses, glob, json, os, re, shlex, subprocess, sys, time

sys.path.insert(0, os.path.dirname(os.path.realpath(__file__)))
import gentle as G  # noqa: E402  (paleta del tema, una sola para todas las vistas)
import handoff as HO  # noqa: E402  (resumenes listos para seguir en un chat nuevo)
import agents as AG  # noqa: E402

BK = os.path.join(os.path.dirname(os.path.dirname(os.path.realpath(__file__))), "bin", "bk")

PROJECTS = os.path.expanduser("~/.claude/projects")
STATE = os.path.expanduser("~/.cache/sketchybar/agents")
CACHE = os.path.expanduser("~/.cache/barrilete/sessions.json")
RECENT = 80
# curses espera un segundo después de un esc por si viene una secuencia (flechas): con esc para cerrar, se
# sentía como si el selector tardara en irse. 25 ms alcanza para las flechas; si la persona definió ESCDELAY, queda.
os.environ.setdefault("ESCDELAY", "25")
SKIP_DIRS = re.compile(r"-private-tmp-|scratch-workspaces|scratchpad")
# bk revive: las sesiones que murieron sin avisar (sid -> cwd, pane, estado, cuándo y por qué)
DEAD = os.path.expanduser("~/.cache/bk/dead.json")
DEAD_DAYS = 7


def read_dead():
    try:
        d = json.load(open(DEAD))
    except Exception:
        return {}
    return d if isinstance(d, dict) else {}


def write_dead(d):
    try:
        os.makedirs(os.path.dirname(DEAD), exist_ok=True)
        tmp = f"{DEAD}.{os.getpid()}"
        json.dump(d, open(tmp, "w"))
        os.replace(tmp, DEAD)
    except OSError:
        pass


def note_dead(sid, s):
    """Anota una sesión que murió sin avisar: se cerró su terminal."""
    d = read_dead()
    d[sid] = {"cwd": s.get("cwd") or "", "pane": s.get("pane") or "", "state": s.get("state") or "",
              "at": int(time.time())}
    write_dead(d)


def dead():
    """Las sesiones anotadas como muertas, de la más vieja a la más nueva. Salen de la lista las que volvieron a
    abrirse (tienen estado otra vez) y las de hace más de DEAD_DAYS días."""
    d, rows = read_dead(), []
    keep = {sid: x for sid, x in d.items() if isinstance(x, dict)
            and not os.path.exists(os.path.join(STATE, sid + ".json"))
            and time.time() - (x.get("at") or 0) < DEAD_DAYS * 86400}
    if keep != d:
        write_dead(keep)
    for sid, x in sorted(keep.items(), key=lambda kv: (kv[1].get("at") or 0, kv[0])):
        path = next(iter(glob.glob(os.path.join(PROJECTS, "*", sid + ".jsonl"))), None)
        meta = transcript_meta(path, {}) if path else {}
        cwd = meta.get("cwd") or x.get("cwd") or ""
        rows.append({"sid": sid, "cwd": cwd, "proj": project_name(cwd) if cwd else "",
                     "at": x.get("at") or 0, "title": meta.get("title") or meta.get("first") or "(sin mensajes)"})
    return rows


def transcript_meta(path, cache):
    """cwd, título y primer mensaje de un transcript (cacheado por mtime)."""
    st = os.stat(path)
    key = path
    c = cache.get(key)
    if c and c.get("mtime") == st.st_mtime:
        return c
    cwd = title = first = ""
    try:
        with open(path, encoding="utf-8", errors="replace") as f:
            for line in f:
                if not cwd and '"cwd"' in line:
                    m = re.search(r'"cwd":"((?:[^"\\]|\\.)*)"', line)
                    if m:
                        cwd = m.group(1).replace("\\\\", "\\")
                if '"custom-title"' in line or '"ai-title"' in line:
                    try:
                        o = json.loads(line)
                        t = o.get("customTitle") or o.get("aiTitle")
                        if t and (o.get("type") == "custom-title" or not title.startswith("!")):
                            title = ("!" + t) if o.get("type") == "custom-title" else t
                    except Exception:
                        pass
                elif not first and '"type":"user"' in line and '"isMeta":true' not in line:
                    try:
                        o = json.loads(line)
                        c_ = o.get("message", {}).get("content")
                        if isinstance(c_, list):
                            c_ = next((x.get("text") for x in c_ if isinstance(x, dict) and x.get("type") == "text"), "")
                        if isinstance(c_, str) and c_.strip() and not c_.startswith("<"):
                            first = " ".join(c_.split())[:120]
                    except Exception:
                        pass
    except OSError:
        pass
    c = {"mtime": st.st_mtime, "cwd": cwd, "title": title.lstrip("!"), "first": first}
    cache[key] = c
    return c


def mark_handoffs(rows, sids):
    """Marca (handoff=True) las filas cuya sesión dejó un resumen listo."""
    for r in rows:
        r["handoff"] = bool(r.get("sid")) and r["sid"] in sids
    return rows


def save_cache(cache):
    try:
        G.save_json(CACHE, cache)
    except OSError:
        pass


def load():
    """(abiertas, recientes)."""
    live = {}  # session_id -> estado
    for f in glob.glob(os.path.join(STATE, "*.json")):
        sid = os.path.basename(f)[:-5]
        if sid.startswith("bk-"):
            continue
        try:
            s = json.load(open(f))
        except Exception:
            continue
        # Corría en una terminal de Orca que ya no existe: se cerró sin que Claude mandara Stop/SessionEnd y el estado
        # quedó congelado ("trabajando" para siempre). Está muerta: va a recientes (enter la retoma) y se borra el
        # estado para que nadie la cuente. Antes se anota en el registro de muertas, que es lo que retoma bk revive.
        if AG.closed(s.get("pane")):
            note_dead(sid, s)
            try:
                os.remove(f)
            except OSError:
                pass
            continue
        live[sid] = s
    try:
        cache = json.load(open(CACHE))
    except Exception:
        cache = {}
    files = []
    for d in os.listdir(PROJECTS) if os.path.isdir(PROJECTS) else []:
        if SKIP_DIRS.search(d):
            continue
        for p in glob.glob(os.path.join(PROJECTS, d, "*.jsonl")):
            try:
                files.append((os.path.getmtime(p), p))
            except OSError:
                pass
    files.sort(reverse=True)
    rows_open, rows_recent = [], []
    names = {h: e["win"] for kind in ("chat", "agent") for h, e in AG.or_terms(kind)}
    seen = set()
    for mtime, p in files[:RECENT]:
        sid = os.path.basename(p)[:-6]
        meta = transcript_meta(p, cache)
        cwd = meta["cwd"] or ""
        proj = project_name(cwd) if cwd else os.path.basename(os.path.dirname(p))
        row = {"sid": sid, "cwd": cwd, "proj": proj, "title": meta["title"] or meta["first"] or "(sin mensajes)",
               "mtime": mtime}
        if sid in live:
            s = live[sid]
            row.update(state=s.get("state"), role=s.get("role"), ref=s.get("ref"), **place(s.get("pane"), names))
            rows_open.append(row)
        else:
            rows_recent.append(row)
        seen.add(sid)
    # Abiertas sin transcript todavía (recién lanzadas): igual se muestran
    for sid, s in live.items():
        if sid not in seen:
            rows_open.append({"sid": sid, "cwd": s.get("cwd", ""), "proj": project_name(s.get("cwd", "")),
                              "title": "(recién abierta)", "mtime": s.get("ts", 0), "state": s.get("state"),
                              "role": s.get("role"), "ref": s.get("ref"), **place(s.get("pane"), names)})
    save_cache(cache)
    rows_open.sort(key=lambda r: -r["mtime"])
    sids = HO.ready_sids()
    return mark_handoffs(rows_open, sids), mark_handoffs(rows_recent, sids)


def place(pane, names):
    """Dónde vive una sesión abierta: {pane, window}. pane es su terminal de Orca si sigue viva (None si corre afuera);
    window, la ventana de bk (bk ls) o, si bk no la abrió, "orca"."""
    if pane not in (AG.or_live() or {}):
        return {"pane": None, "window": None}
    return {"pane": pane, "window": names.get(pane) or "orca"}


def project_name(cwd):
    parts = cwd.rstrip("/").split("/")
    if len(parts) > 1 and parts[-2].endswith("-wt"):
        return parts[-2][:-3] + "#" + parts[-1]
    if "/.claude/worktrees/" in cwd:
        return cwd.split("/.claude/worktrees/")[0].rsplit("/", 1)[-1] + "~wt"
    return parts[-1] or "~"


def ago(ts):
    if not ts:
        return ""
    d = time.time() - ts
    if d < 3600:
        return f"hace {int(d // 60)}m"
    if d < 86400:
        return time.strftime("hoy %H:%M", time.localtime(ts)) if time.localtime(ts).tm_yday == time.localtime().tm_yday \
            else time.strftime("ayer %H:%M", time.localtime(ts))
    if d < 7 * 86400:
        return time.strftime("%a %H:%M", time.localtime(ts))
    return time.strftime("%d/%m", time.localtime(ts))


STATE_TXT = {k: G.STATES[k][1] for k in ("background", "working", "waiting", "done", "idle", "ended")}


def quiet(*cmd, env=None):
    return subprocess.run(cmd, stdout=subprocess.DEVNULL, stderr=subprocess.DEVNULL, env=env).returncode


def show(handle):
    if quiet(AG.OR_BIN, "terminal", "focus", "--terminal", handle, "--json") != 0:
        print(f"bk: Orca no mostró la terminal {handle}", file=sys.stderr)


def resume(r, cwd):
    """Retomar una sesión cerrada: un chat más en el workspace de su proyecto (bk chat), que arranca con
    claude --resume en la carpeta de la sesión (Claude la busca por carpeta). Devuelve si se abrió."""
    env = dict(os.environ, BK_CHAT_PROVIDER="cc", BK_PROJECT=cwd,
               WS_CHAT_CMD=f"cd {shlex.quote(cwd)} && exec claude --resume {shlex.quote(r['sid'])}")
    if quiet(BK, "chat", env=env) != 0:
        print("bk: no pude abrir el chat en Orca (probá: bk chat)", file=sys.stderr)
        return False
    return True


def revive(args):
    """bk revive [--dry-run] [--forget] [<id>…]: retoma todos juntos los chats que murieron sin avisar (los que
    anota load()), cada uno como Enter sobre una reciente. Con ids (o su principio), solo esos; --forget los saca
    de la lista sin retomarlos. Devuelve el código de salida."""
    dry = "--dry-run" in args or bool(os.environ.get("BK_DRY"))
    forget = "--forget" in args
    want = [a for a in args if not a.startswith("--")]
    load()   # anota las que murieron desde la última vez que alguien miró
    rows = dead()
    if want:
        picked = []
        for w in want:
            found = [r for r in rows if r["sid"].startswith(w)]
            if len(found) != 1:
                print(f"bk: {'no hay un' if not found else 'hay más de un'} chat muerto anotado que empiece con {w}"
                      " (bk revive --dry-run los lista)", file=sys.stderr)
                return 1
            picked += [r for r in found if r not in picked]
        rows = picked
    if not rows:
        print("no hay chats muertos anotados")
        return 0
    print(f"{len(rows)} {'chat muerto' if len(rows) == 1 else 'chats muertos'}:")
    for r in rows:
        print(f"  {r['sid'][:8]}  {r['proj']:<24} {ago(r['at']):<11} {r['title'][:60]}")
    if dry:
        print("(dry-run: no se retomó ni se olvidó nada)")
        return 0
    failed = []
    if not forget:
        for r in rows:
            cwd = r["cwd"] if r["cwd"] and os.path.isdir(r["cwd"]) else os.path.expanduser("~")
            if not resume(r, cwd):
                failed.append(r["sid"])
    d = read_dead()
    for r in rows:
        if r["sid"] not in failed:
            d.pop(r["sid"], None)
    write_dead(d)
    done = len(rows) - len(failed)
    print(f"{'olvidados' if forget else 'retomados'}: {done}" + (f" · no se pudo: {' '.join(s[:8] for s in failed)}" if failed else ""))
    return 1 if failed else 0


def open_row(r):
    """(mensaje de error | None, lo que se hace después de cerrar curses)."""
    if r.get("pane"):
        return None, lambda: show(r["pane"])
    if r.get("state"):   # abierta pero fuera de Orca (otra terminal): no duplicarla
        return "esa sesión está abierta en otra terminal: retomala ahí", None
    cwd = r["cwd"] if r["cwd"] and os.path.isdir(r["cwd"]) else os.path.expanduser("~")
    return None, lambda: resume(r, cwd)


def ui(scr):
    curses.curs_set(0)
    curses.use_default_colors()
    A = G.curses_attrs()
    MAUVE, GREEN, YELLOW, RED, BLUE, GRAY = (A[k] for k in ("rose", "green", "amber", "red", "iris", "muted"))
    st_color = {k: A[G.STATES[k][2]] for k in STATE_TXT}   # el color de cada estado
    opened, recent = load()
    query, typing, sel, top, msg = "", False, 0, 0, ""

    while True:
        q = query.lower()
        match = lambda r: not q or q in f"{r['proj']} {r['title']} {r.get('window') or ''}".lower()
        items = [("h", "abiertas")] + [("r", r) for r in opened if match(r)] + \
                [("h", "recientes")] + [("r", r) for r in recent if match(r)]
        selectable = [i for i, it in enumerate(items) if it[0] == "r"]
        sel = max(0, min(sel, len(selectable) - 1))
        H, W = scr.getmaxyx()
        body = H - 3
        cur = selectable[sel] if selectable else -1
        if cur < top:
            top = cur
        if cur >= top + body:
            top = cur - body + 1
        scr.erase()
        scr.addnstr(0, 0, " sesiones de Claude ", W - 1, MAUVE | curses.A_BOLD)
        if query or typing:
            scr.addnstr(0, 21, f"/ {query}" + ("▏" if typing else ""), W - 22, YELLOW)
        wcol = min(max([10] + [len(r.get("window") or "afuera") for r in opened]), max(10, W // 3))
        for row, i in enumerate(range(top, min(len(items), top + body)), 1):
            kind, it = items[i]
            if kind == "h":
                scr.addnstr(row, 0, f"─ {it} " + "─" * W, W - 1, MAUVE)
                continue
            attr = curses.A_REVERSE if i == cur else 0
            if it.get("state"):
                mark = "↪" if it.get("handoff") else "●"
                where = it.get("window") or "afuera"
                st = STATE_TXT.get(it["state"], it["state"] or "")
                head = f" {mark} {where:<{wcol}} {it['proj'][:18]:<18} "
                tail = f" {st:<10} {ago(it['mtime']):>12} "
                mid = f"{(it.get('role') or '')[:11]:<11} {it['title']}"
                scr.addnstr(row, 0, " " * (W - 1), W - 1, attr)
                scr.addnstr(row, 0, head, W - 1, attr | (BLUE if it.get("pane") else GRAY))
                scr.addnstr(row, len(head), mid[: max(0, W - 1 - len(head) - len(tail))], W - 1 - len(head), attr)
                if W - 1 - len(tail) > len(head):
                    scr.addnstr(row, W - 1 - len(tail), tail, len(tail), attr | st_color.get(it["state"], 0))
            else:
                head = f" {'↪' if it.get('handoff') else ' '} {it['proj'][:29]:<29} "
                tail = f" {ago(it['mtime']):>12} "
                scr.addnstr(row, 0, " " * (W - 1), W - 1, attr)
                scr.addnstr(row, 0, head, W - 1, attr | BLUE)
                scr.addnstr(row, len(head), it["title"][: max(0, W - 1 - len(head) - len(tail))], W - 1 - len(head), attr)
                if W - 1 - len(tail) > len(head):
                    scr.addnstr(row, W - 1 - len(tail), tail, len(tail), attr | GRAY)
        help_ = "escribí para buscar · enter abrir · esc listo" if typing else \
            "↑↓ moverse · / buscar · enter abrir · r recargar · q salir"
        if not typing and cur >= 0 and items[cur][1].get("handoff"):
            it = items[cur][1]
            help_ = (f"↪ dejó el resumen para seguir: bk chat --desde {it['sid'][:8]} "
                     "(o «Seguir desde» en bk new) · " + help_)
        scr.addnstr(H - 1, 0, (msg or help_)[: W - 1], W - 1, (RED if msg else GRAY))
        msg = ""
        scr.refresh()

        k = scr.get_wch()
        if typing:
            if k in ("\x1b", "\n") or k == curses.KEY_ENTER:
                typing = False
                if k != "\x1b":
                    continue
            elif k in (curses.KEY_BACKSPACE, "\x7f", "\b"):
                query = query[:-1]
            elif isinstance(k, str) and k.isprintable():
                query += k
                sel = 0
            continue
        if k in ("q", "\x1b"):
            if query and k == "\x1b":
                query = ""
                continue
            return None
        if k in (curses.KEY_DOWN, "j"):
            sel += 1
        elif k in (curses.KEY_UP, "k"):
            sel -= 1
        elif k == "/":
            typing = True
        elif k == "r":
            opened, recent = load()
        elif k in ("\n", curses.KEY_ENTER) and cur >= 0:
            err, after = open_row(items[cur][1])
            if err:
                msg = err
            else:
                return after


def main():
    if sys.argv[1:2] == ["revive"]:
        sys.exit(revive(sys.argv[2:]))
    if not sys.stdout.isatty():
        o, r = load()
        for x in o:
            print("↪" if x.get("handoff") else "●", x.get("window") or "afuera", x["proj"], STATE_TXT.get(x.get("state"), ""), x["title"][:60], sep="\t")
        for x in r[:20]:
            print("↪" if x.get("handoff") else " ", x["proj"], ago(x["mtime"]), x["title"][:60], sep="\t")
        return
    after = curses.wrapper(ui)
    if after:
        after()


if __name__ == "__main__":
    main()
