#!/usr/bin/env python3
"""Resumen para seguir en un chat nuevo (handoff): siempre el mismo formato, en un archivo.

Cuando un chat carga mucho contexto (el aviso rojo de context_hook.py) o se lo pedís a mano (bk handoff), el agente
escribe ~/.local/state/bk/handoffs/<session_id>.md con la plantilla de abajo. `bk chat --desde <chat|sesión>` (o
"Seguir desde" en bk new) abre un chat nuevo con la misma cuenta y carpeta, le manda ese archivo como primer
mensaje y lo borra.

Al lado del .md queda <session_id>.json con de dónde viene (chat, carpeta, rama y cuenta). Lo escribe
bk al pedir el resumen, no el agente: así `--desde abra-2` encuentra el archivo y la cuenta sin depender de lo que el
agente haya copiado. BK_HANDOFF_DIR cambia la carpeta (los tests).

El .json anota también quién pidió el resumen (`via`): "persona" si fue con bk handoff, "aviso" si fue el aviso
rojo. Cuando el agente guarda el .md, context_hook.py corre `bk handoff --listo <session_id>`: si lo pidió la
persona, bk abre solo el chat nuevo; si fue el aviso, queda listo hasta que alguien lo tome.

  handoff.py pedido [--sid S] [--pane P] [--cwd D]   el pedido al agente, con la plantilla (y deja el .json)
  handoff.py find <chat|session_id>                 "sid<TAB>carpeta<TAB>cuenta<TAB>sesión" del resumen listo
  handoff.py take <session_id>                      imprime el resumen y lo borra (.md y .json)
  handoff.py brief <session_id>                     el título y el estado del resumen, en dos líneas (el nombre del chat nuevo)
  handoff.py list                                   los resumenes listos: "sid<TAB>chat<TAB>nombre"
  handoff.py listo <session_id>                     "via<TAB>de dónde" la primera vez que el resumen está escrito
  handoff.py dir                                    la carpeta de los resumenes

bk s (sessions.py) marca con ↪ el chat cuya sesión dejó un resumen listo.
"""
import glob, json, os, subprocess, sys, time

MAX_LINES = 40
STALE = 14 * 86400   # un .json sin resumen, después de dos semanas, se borra


def folder():
    return os.environ.get("BK_HANDOFF_DIR") or os.path.expanduser("~/.local/state/bk/handoffs")


def md_path(sid):
    return os.path.join(folder(), os.path.basename(sid) + ".md")


def meta_path(sid):
    return os.path.join(folder(), os.path.basename(sid) + ".json")


def sh(*a):
    try:
        r = subprocess.run(a, capture_output=True, text=True, timeout=2)
        return r.stdout.strip() if r.returncode == 0 else ""
    except Exception:
        return ""


def origin(sid, pane=None, cwd=None):
    """De dónde viene: lo que bk sabe de la sesión (su terminal, git, cuenta), sin preguntarle al agente."""
    pane = pane or os.environ.get("ORCA_TERMINAL_HANDLE", "")
    session = name = account = ""
    state_dir = os.environ.get("BK_AGENT_STATE_DIR", os.path.expanduser("~/.cache/sketchybar/agents"))
    try:
        with open(os.path.join(state_dir, os.path.basename(sid) + ".json")) as f:
            agent = json.load(f)
    except (OSError, ValueError):
        agent = {}
    provider = agent.get("provider") or "claude"
    account = agent.get("account", "")
    if pane:
        # El pane es el handle de la terminal de Orca y el chat se conoce por el registro de bk
        # (~/.cache/bk/orca/terminals.json): su ventana, su nombre y su cuenta
        try:
            with open(os.environ.get("BK_ORCA_REG") or os.path.expanduser("~/.cache/bk/orca/terminals.json")) as f:
                reg = json.load(f).get(pane) or {}
        except (OSError, ValueError):
            reg = {}
        session, name = reg.get("win", ""), reg.get("name", "")
        account = reg.get("account", "") or account
        cwd = cwd or reg.get("dir", "")
    cwd = cwd or os.getcwd()
    account = account or os.environ.get(f"BK_ACCOUNT_{provider.upper()}", "") or "default"
    top = sh("git", "-C", cwd, "rev-parse", "--show-toplevel") or cwd
    branch = sh("git", "-C", cwd, "branch", "--show-current")
    return {"sid": sid, "session": session, "name": name, "cwd": top, "branch": branch,
            "account": account, "provider": provider, "ts": int(time.time())}


def origin_line(o):
    where = o.get("session") or "fuera de un chat de bk"
    if o.get("name"):
        where += f" «{o['name']}»"
    branch = f"rama {o['branch']} en {o['cwd']}" if o.get("branch") else o["cwd"]
    return f"De dónde: sesión {o['sid']} · {where} · {branch} · cuenta {o['account']}"


def template(o):
    return f"""# Seguir desde {o['sid'][:8]}: <en qué andabas, en pocas palabras>
{origin_line(o)}

## Hecho
- <qué quedó listo, con su commit, PR o issue>

## Falta (en orden)
1. Primer paso: <lo próximo, concreto: el archivo, el comando o la prueba>
2. <…>

## Te espera a vos
- <aprobaciones, merges, `bk approve …`; "nada" si no hay>

## No tocar
- <lo que lleva otra sesión o un agente, y quién; "nada" si no hay>

## Archivos y comandos
- <rutas y comandos clave para retomar>"""


def pedido(o):
    path = md_path(o["sid"]).replace(os.path.expanduser("~"), "~", 1)
    desde = f"`bk chat --desde {o['sid']}`"
    if o.get("via") == "persona":
        after = (f"Al guardarlo, bk abre solo el chat nuevo con este resumen: decile a la persona que siga ahí "
                 f"(si no se abrió: {desde}, o «Seguir desde» en bk new).")
    else:
        after = (f"Después decile a la persona que siga con {desde} (o «Seguir desde» en bk new), "
                 f"que abre el chat nuevo con este resumen.")
    return (f"Dejá el resumen para seguir en un chat nuevo: escribilo en {path} (con la herramienta de escritura de archivos o un comando de shell), con esta plantilla. "
            f"Las seis secciones siempre, en este orden; reemplazá lo que está entre <> y no cambies la línea "
            f"«De dónde». Viñetas cortas, como mucho {MAX_LINES} líneas: es el primer mensaje del chat nuevo, que no "
            f"sabe nada de esta conversación.\n\n{template(o)}\n\n"
            f"{after}")


def save_meta(o):
    os.makedirs(folder(), exist_ok=True)
    tmp = meta_path(o["sid"]) + ".tmp"
    with open(tmp, "w") as f:
        json.dump(o, f, ensure_ascii=False)
    os.replace(tmp, meta_path(o["sid"]))


def request(sid, pane=None, cwd=None, via="aviso"):
    """El pedido al agente; deja el .json con de dónde viene y quién lo pidió (si no puede, el pedido igual sale).
    Un pedido de la persona que todavía no se escribió no lo pisa el aviso rojo: sigue siendo de la persona."""
    o = origin(sid, pane, cwd)
    old = load_meta(sid) or {}
    waiting = old.get("via") == "persona" and not old.get("listo") and not os.path.exists(md_path(sid))
    o["via"] = "persona" if via == "persona" or waiting else "aviso"
    try:
        save_meta(o)
    except OSError:
        pass
    return pedido(o)


def load_meta(sid):
    try:
        with open(meta_path(sid)) as f:
            return json.load(f)
    except (OSError, ValueError):
        return None


def ready():
    """Los resumenes escritos, el más nuevo primero: [(mtime, meta)]. Borra los .json viejos sin resumen."""
    out = []
    for m in glob.glob(os.path.join(folder(), "*.json")):
        sid = os.path.basename(m)[:-5]
        md = md_path(sid)
        if not os.path.exists(md):
            try:
                if time.time() - os.path.getmtime(m) > STALE:
                    os.remove(m)
            except OSError:
                pass
            continue
        if os.path.getsize(md) == 0:
            continue
        meta = load_meta(sid) or {"sid": sid}
        meta["sid"] = sid
        out.append((os.path.getmtime(md), meta))
    return sorted(out, key=lambda x: -x[0])


def ready_sids():
    """Las sesiones de Claude que dejaron un resumen listo (bk s las marca con ↪)."""
    try:
        return {m["sid"] for _, m in ready()}
    except OSError:
        return set()


def find(q):
    q = q.strip().lstrip("#")
    for _, m in ready():
        if q and (q in (m.get("sid"), m.get("session")) or (len(q) >= 8 and m["sid"].startswith(q))):
            return m
    return None


def listo(sid):
    """El agente guardó el resumen: quién lo había pedido ("persona" o "aviso"), una sola vez por pedido (el
    agente puede guardar el archivo más de una vez). None si no hay resumen, no hay .json o ya se avisó."""
    m = load_meta(sid)
    try:
        if not m or m.get("listo") or os.path.getsize(md_path(sid)) == 0:
            return None
        m["listo"] = int(time.time())
        save_meta(m)
    except OSError:
        return None
    m.setdefault("via", "aviso")
    return m


def brief(sid, limit=70):
    """(título, estado) del resumen, para nombrar el chat nuevo antes de que diga nada: el título sale de la
    primera línea («# Seguir desde <sesión>: <título>») y el estado, del primer paso de «Falta». Lo que quedó como
    <placeholder> de la plantilla no cuenta."""
    try:
        with open(md_path(sid)) as f:
            lines = f.read().splitlines()
    except OSError:
        return "", ""

    def clean(s):
        s = " ".join(s.replace("`", "").replace("\t", " ").split()).rstrip(".").strip()
        if not s or (s.startswith("<") and s.endswith(">")):
            return ""
        return s if len(s) <= limit else s[: limit - 1].rstrip() + "…"

    title = status = ""
    if lines and lines[0].startswith("#") and ":" in lines[0]:
        title = clean(lines[0].split(":", 1)[1])
    falta = False
    for line in lines:
        if line.startswith("## "):
            falta = line[3:].strip().lower().startswith("falta")
            continue
        s = line.strip()
        if falta and s[:1].isdigit() and "." in s[:4]:
            s = s.split(".", 1)[1].strip()
            if s.lower().startswith("primer paso:"):
                s = s.split(":", 1)[1]
            status = clean(s)
            break
    return title, status


def take(sid):
    try:
        with open(md_path(sid)) as f:
            text = f.read()
    except OSError:
        return None
    for p in (md_path(sid), meta_path(sid)):
        try:
            os.remove(p)
        except OSError:
            pass
    return text


def main(argv):
    cmd = argv[0] if argv else ""
    if cmd == "pedido":
        opts = dict(zip(argv[1::2], argv[2::2]))
        sid = opts.get("--sid")
        if not sid:
            sys.exit("bk: no sé qué sesión es esta (falta --sid)")
        print(request(sid, opts.get("--pane"), opts.get("--cwd"), via="persona"))
    elif cmd == "find" and len(argv) > 1:
        m = find(argv[1])
        if not m:
            sys.exit(1)
        # «session» va al final: es lo único que puede venir vacío, y `read` con IFS de tab junta los tabs seguidos
        print("\t".join([m["sid"], m.get("cwd") or "", m.get("account") or "default",
                          m.get("provider") or "claude", m.get("session") or ""]))
    elif cmd == "take" and len(argv) > 1:
        text = take(argv[1])
        if text is None:
            sys.exit(1)
        sys.stdout.write(text)
    elif cmd == "listo" and len(argv) > 1:
        m = listo(argv[1])
        if not m:
            sys.exit(1)
        where = (m.get("session") or m["sid"][:8]) + (f" «{m['name']}»" if m.get("name") else "")
        print("\t".join([m["via"], where]))
    elif cmd == "brief" and len(argv) > 1:
        print("\n".join(brief(argv[1])))
    elif cmd == "dir":
        print(folder())
    elif cmd == "list":
        for _, m in ready():
            print("\t".join([m["sid"], m.get("session") or "", m.get("name") or ""]))
    else:
        sys.exit(__doc__)


if __name__ == "__main__":
    main(sys.argv[1:])
