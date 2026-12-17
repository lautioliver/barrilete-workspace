#!/usr/bin/env python3
"""Quién es quién entre los agentes de bk: nombre de ventana, título del issue/PR y si te espera.

  agents.py list                 tabla para `bk ls` (los que te esperan primero)
  agents.py resolve <algo>       ventana de un agente por nombre, número (#240, 218) o palabra del título
  agents.py auto                 el único agente que te espera (para `bk say "mensaje"` sin nombre)
  agents.py pick                 selector en la terminal; imprime la ventana elegida
  agents.py waiting [--json]     los que te esperan, con su pregunta
  agents.py subs <palabra>       el transcript del subagente vivo cuya descripción coincide (para bk sub)

Los chats de los workspaces (bk-kit-2…) también se nombran: por su nombre (bk name / bk chat --nombre),
por el de /rename o por el título que les puso Claude. resolve los devuelve como chat:<sesión>.
  agents.py warm                 busca los títulos que falten (bk lo corre al lanzar un agente)
  agents.py states               los estados de esta máquina en JSON (bk _states; lo pide otra máquina de Herdr)

resolve/auto/pick imprimen la ventana en stdout. Si no pueden decidir salen con 3 (varios) o 4 (ninguno)
y explican en stderr; con una terminal, resolve y auto abren el selector en vez de fallar.
"""
import json
import os
import re
import shutil
import subprocess
import sys
import time
import unicodedata
from concurrent.futures import ThreadPoolExecutor

import tasks as TK   # tareas de los agentes (ADR-005 del kit): estado final, propuestas y cola de bk say
import gentle as G   # paleta del tema, la misma que el riel

SESSION = os.environ.get("BK_SESSION", "agents")
STATE_DIR = os.environ.get("BK_STATE_DIR", os.path.expanduser("~/.cache/sketchybar/agents"))
PROJECTS = os.environ.get("BK_PROJECTS") or os.path.expanduser("~/.claude/projects")
TITLES = os.path.join(os.environ.get("BK_CACHE_DIR", os.path.expanduser("~/.cache/bk")), "titles.json")
WIN_RE = re.compile(r"^(?:[\w.-]+-)?(i|pr|f)(\d+)$")   # i218, pr241, f240, abra-i12

R, DIM, BOLD = "\033[0m", "\033[2m", "\033[1m"
ROSE, AMBER, GREEN, IRIS = G.ROSE, G.AMBER, G.GREEN, G.IRIS


_HC_HUNG = []   # Herdr u Orca no respondió a tiempo: no se lo vuelve a esperar en esta consulta (gather() empieza de nuevo con Orca)


def sh(*args, timeout=5):
    """La salida del comando, o "" si falla. Si hc (Herdr) no responde a tiempo una vez, las demás llamadas a hc de
    esta corrida devuelven "" enseguida: con Herdr colgado, bk ls y los paneles no suman una espera por terminal."""
    hc = bool(args) and args[0] in (HC, OR_BIN)
    if hc and _HC_HUNG:
        return ""
    try:
        return subprocess.run(args, capture_output=True, text=True, timeout=timeout).stdout
    except subprocess.TimeoutExpired:
        if hc:
            _HC_HUNG.append(True)
        return ""
    except Exception:   # OSError, un argumento roto: como si no hubiera respondido
        return ""


# ---------- tmux, Herdr u Orca ----------
# Con Herdr (bk backend herdr, lib/herdr.sh) no hay ventanas de tmux (con Orca, más abajo, tampoco): cada agente y cada chat es una terminal de
# herdr-core con etiquetas bk.* y su "pane" es la dirección de la terminal (t7), la misma que anota el hook.
# hc por su ruta si no está en el PATH: el hook de estado (hooks/agent_state.sh) corre con un PATH corto.
HC = os.environ.get("BK_HC") or shutil.which("hc") or os.path.expanduser("~/.local/bin/hc")
_HC_CWD = {}      # dirección -> carpeta, de la última consulta
_HC_LABELS = {}   # dirección -> etiquetas bk.* de la terminal


def backend():
    """tmux, herdr u orca: lo mismo que decide bin/bk (BK_BACKEND; si no, ~/.config/bk/backend)."""
    b = os.environ.get("BK_BACKEND", "")
    real = os.environ.get("BK_TEST_REAL_HOME", "") if os.environ.get("BK_TEST_STRICT") == "1" else ""
    home = os.path.expanduser("~")
    if not b and not (real and os.path.exists(real) and os.path.exists(home) and os.path.samefile(home, real)):   # en los checks, la config real no cuenta
        try:
            with open(os.path.expanduser("~/.config/bk/backend")) as f:
                b = f.read().strip()
        except OSError:
            b = ""
    if not b and os.environ.get("BK_TEST_STRICT") == "1":   # como bin/bk: en los checks, un test dice su backend
        print("bk: este test corre lib/agents.py sin backend: fijá BK_BACKEND (tmux, herdr, orca) o ~/.config/bk/backend en su HOME",
              file=sys.stderr)
        sys.exit(3)
    if not b:   # sin nada: Orca, o tmux si no está el comando orca (lo mismo que bin/bk)
        return "orca" if shutil.which(os.environ.get("BK_ORCA") or "orca") else "tmux"
    return b if b in ("herdr", "orca") else "tmux"


def pane_machine(pane):
    """Nombre de la otra máquina de Herdr si la terminal es <máquina>/<t>; "" si corre en esta."""
    return pane.split("/", 1)[0] if backend() == "herdr" and "/" in (pane or "") else ""


# Con Orca (bk backend orca, lib/orca.sh) Orca no deja etiquetar terminales: bk anota las suyas en un registro
# ({handle: {kind, win, project, role, ref, dir, wt…}}) y su "pane" es el handle (term_…), el de ORCA_TERMINAL_HANDLE.
OR_BIN = os.environ.get("BK_ORCA") or "orca"
OR_REG = os.environ.get("BK_ORCA_REG") or os.path.expanduser("~/.cache/bk/orca/terminals.json")


_OR_LIVE = []   # la lista de esta consulta (una a Orca por gather(), no una por chats() y windows())


def or_live():
    """Cacheada hasta el próximo gather(). {handle: carpeta de su workspace} de las terminales vivas de Orca, o None si Orca no responde (como or_live de lib/orca.sh)."""
    if not _OR_LIVE:
        _OR_LIVE.append(_or_live())
    return _OR_LIVE[0]


def _or_live():
    try:
        j = json.loads(sh(OR_BIN, "terminal", "list", "--json") or "{}")
        ts = j["result"]["terminals"]
        if j.get("ok") is not True or not isinstance(ts, list):
            return None
        out = {}
        for t in ts:
            wt = t.get("worktreePath") or ""
            if not wt:
                wid = t.get("worktreeId") or ""
                wt = wid.split("::")[-1] if "::" in wid else ""
            out[t["handle"]] = wt
        return out
    except (ValueError, KeyError, TypeError, AttributeError):
        return None


def or_terms(kind):
    """Terminales de Orca del registro de bk con ese tipo que siguen vivas en su workspace: [(handle, entrada)].
    Vacío si Orca no responde (no se sabe cuáles viven)."""
    try:
        reg = json.load(open(OR_REG))
    except (OSError, ValueError):
        return []
    live = or_live()
    if not isinstance(reg, dict) or live is None:
        return []
    out = []
    for h, e in reg.items():
        if not isinstance(e, dict) or e.get("kind") != kind or h not in live or not e.get("win"):
            continue
        if (e.get("wt") or "") != "" and live[h] != "" and live[h] != e["wt"]:   # un handle que ahora es de otra terminal
            continue
        _HC_CWD[h] = e.get("dir") or ""
        _HC_LABELS[h] = {"bk.win": e["win"], "bk.role": e.get("role") or "", "bk.ref": e.get("ref") or "",
                         "bk.name": e.get("name") or ""}
        out.append((h, e))
    return out


def hc_terms(kind):
    """Terminales vivas de Herdr con bk.kind=<kind>: [(dirección, etiquetas)]. Vacío si Herdr no responde."""
    try:
        ls = json.loads(sh(HC, "ls", "--json", "--label", f"bk.kind={kind}") or "{}")
    except ValueError:
        return []
    no_remote = os.environ.get("BK_REMOTE") == "0"
    out = []
    for t in ls.get("terminals") or []:
        addr = t.get("address") or ""
        if no_remote and "/" in addr:
            continue
        try:
            g = json.loads(sh(HC, "get", addr, "--json") or "{}")
        except ValueError:
            continue
        labels = g.get("labels") or {}
        if not addr or not labels.get("bk.win"):
            continue
        _HC_CWD[addr] = (g.get("foreground") or {}).get("cwd") or g.get("cwd") or t.get("cwd") or ""
        _HC_LABELS[addr] = labels
        out.append((addr, labels))
    return out


def _or_unwrap(tail, info):
    """Las filas de la pantalla de Orca, con las cortadas al ancho de la terminal (tailRows[i].wrapped) unidas a la
    anterior, como tmux con -J. Sin tailRows, cada fila es una línea."""
    rows = [str(x) for x in tail]
    if not isinstance(info, list) or len(info) != len(rows):
        return rows
    out, gap = [], 0
    for row, meta in zip(rows, info):
        meta = meta if isinstance(meta, dict) else {}
        if out and meta.get("wrapped") is True:
            out[-1] += " " * gap + row   # Orca saca los espacios del final de la fila: se los vuelve a poner
        else:
            out.append(row)
        sp = meta.get("trailingSpaces")
        gap = sp if isinstance(sp, int) and 0 < sp < 200 else 0
    return out


def pane_text(pane, lines=40):
    """Lo último que se ve en el pane (tmux) o en la terminal (Herdr, Orca)."""
    if backend() == "orca":
        try:
            term = json.loads(sh(OR_BIN, "terminal", "read", "--terminal", pane, "--screen", "--json") or "{}")["result"]["terminal"]
            tail, info = term["tail"], term.get("tailRows")
        except (ValueError, KeyError, TypeError, AttributeError):
            return ""
        if isinstance(tail, str):
            tail, info = tail.splitlines(), None
        if not isinstance(tail, list):   # null, un número…: sin pantalla
            return ""
        return "\n".join(_or_unwrap(tail, info)[-lines:])
    if backend() == "herdr":
        if "/" in (pane or ""):   # que una máquina remota tarde no marca como colgado al Herdr local
            try:
                r = subprocess.run([HC, "read", pane, "--lines", str(lines)],
                                   capture_output=True, text=True, timeout=float(REMOTE_TIMEOUT))
                return r.stdout if r.returncode == 0 else ""
            except Exception:
                return ""
        return sh(HC, "read", pane, "--lines", str(lines))
    return sh("tmux", "capture-pane", "-p", "-J", "-t", pane, "-S", f"-{lines}")


def pane_cwd(pane):
    if backend() in ("herdr", "orca"):
        return _HC_CWD.get(pane, "")
    return sh("tmux", "display-message", "-p", "-t", pane, "#{pane_current_path}").strip()


def fold(s):
    """minúsculas y sin acentos, para buscar 'glosario' en 'Glosário' o 'ddd' en 'DDD'."""
    return "".join(c for c in unicodedata.normalize("NFD", s or "").casefold() if unicodedata.category(c) != "Mn")


# ---------- títulos (cache por repo#número; se buscan una sola vez) ----------
def load_titles():
    try:
        return json.load(open(TITLES))
    except (OSError, ValueError):
        return {}


def repo_of(cwd):
    """owner/repo del primer remoto de GitHub: origin primero, después cualquiera (workspace usa «respaldo»;
    con solo origin, alt+i y alt+r decían «no tiene un origin de GitHub»). "" sin ninguno."""
    names = sh("git", "-C", cwd, "remote").split()
    for r in sorted(names, key=lambda n: n != "origin"):
        url = sh("git", "-C", cwd, "remote", "get-url", r).strip()
        m = re.search(r"github\.com[:/]([^/]+/[^/]+?)(?:\.git)?/?$", url)
        if m:
            return m.group(1)
    return ""


def pr_of_branch(cwd, titles, fetch=True):
    """Número del PR abierto desde la rama de ese worktree (i218 trabaja en el PR #240)."""
    if not cwd or not os.path.isdir(cwd):
        return ""
    branch = sh("git", "-C", cwd, "branch", "--show-current").strip()
    repo = repo_of(cwd)
    if not branch or not repo or branch in ("main", "master"):
        return ""
    key = f"{repo}@{branch}"
    if titles.get(key):
        return titles[key]
    if not fetch:
        return ""
    env = {k: v for k, v in os.environ.items() if k not in ("GH_CONFIG_DIR", "GH_TOKEN")}
    try:
        n = subprocess.run(["gh", "pr", "list", "-R", repo, "--head", branch, "--state", "all", "--json", "number",
                            "-q", ".[0].number // empty"], capture_output=True, text=True, timeout=6, env=env).stdout.strip()
    except (OSError, subprocess.SubprocessError):
        n = ""
    if n.isdigit():   # solo se guarda cuando hay PR: si todavía no lo abrió, se vuelve a buscar
        titles[key] = n
        save_titles(titles)
    return n


def save_titles(titles):
    try:
        G.save_json(TITLES, titles, ensure_ascii=False)
    except OSError:
        pass


def title_for(cwd, num, titles, fetch=True):
    if not cwd or not num:
        return ""
    repo = repo_of(cwd) if os.path.isdir(cwd) else ""
    key = f"{repo}#{num}"
    if not repo:
        return ""
    if key in titles:
        return titles[key]
    if not fetch:
        return ""
    env = {k: v for k, v in os.environ.items() if k not in ("GH_CONFIG_DIR", "GH_TOKEN")}
    try:   # el endpoint de issues sirve también para PRs
        t = subprocess.run(["gh", "api", f"repos/{repo}/issues/{num}", "--jq", ".title"],
                           capture_output=True, text=True, timeout=6, env=env).stdout.strip()
    except (OSError, subprocess.SubprocessError):
        t = ""
    if t:
        titles[key] = t
        save_titles(titles)
    return t


# ---------- pantalla del agente: ¿te está preguntando algo? ----------
def last_question(pane):
    """La última línea con '?' de lo que escribió el agente, si su último mensaje termina preguntando."""
    if not pane:
        return ""
    text = pane_text(pane, 40)
    lines = [l.rstrip() for l in text.splitlines()]
    # cortar en el prompt de Claude Code (la caja con ❯) y la línea de estado de abajo
    for i in range(len(lines) - 1, -1, -1):
        if lines[i].lstrip().startswith("❯"):
            lines = lines[:i]
            break
    # y quedarse con lo posterior a tu último mensaje (otro ❯ más arriba): una pregunta ya respondida no cuenta
    for i in range(len(lines) - 1, -1, -1):
        if lines[i].lstrip().startswith("❯"):
            lines = lines[i + 1:]
            break
    noise = re.compile(r"/clear to save|Update installed|Tip:|ctrl\+|shift\+tab|esc to interrupt|"
                       r"^\s*[✻✢✶✳·*]\s+\w+.*(for \d|…)")   # "✻ Baked for 3m", avisos de Claude Code
    body = [l for l in lines if l.strip() and not re.fullmatch(r"[\s─━╭╮╰╯│]*", l) and not noise.search(l)]
    tail = body[-8:]
    for l in reversed(tail):
        if "?" in l:
            return re.sub(r"^[\s⏺•\-\d.]+", "", l).strip()
    return ""


# ---------- sesiones de Claude: título y subagentes ----------
_TITLE_CACHE = {}


def session_title(sid):
    """El nombre de la sesión de Claude: el de /rename si lo tiene; si no, el que le puso Claude."""
    if not sid:
        return ""
    import glob
    files = glob.glob(os.path.join(PROJECTS, "*", f"{sid}.jsonl"))
    if not files:
        return ""
    f = files[0]
    try:
        mt = os.path.getmtime(f)
    except OSError:
        return ""
    if _TITLE_CACHE.get(f, (None,))[0] == mt:
        return _TITLE_CACHE[f][1]
    custom = ai = ""
    try:
        with open(f, errors="replace") as fh:
            for l in fh:
                if '"custom-title"' in l or '"ai-title"' in l:
                    try:
                        e = json.loads(l)
                    except ValueError:
                        continue
                    custom = e.get("customTitle") or custom
                    ai = e.get("aiTitle") or ai
    except OSError:
        pass
    t = custom or ai
    _TITLE_CACHE[f] = (mt, t)
    return t


def subagents(sid):
    """Descripciones de los subagentes vivos de una sesión (herramienta Agent), lo más nuevo primero."""
    if not sid:
        return []
    import glob
    out, now = [], time.time()
    for m in glob.glob(os.path.join(PROJECTS, "*", sid, "subagents", "agent-*.meta.json")):
        j = m[: -len(".meta.json")] + ".jsonl"
        try:
            if now - os.path.getmtime(j) > 600:
                continue
            meta = json.load(open(m))
        except (OSError, ValueError):
            continue
        if not meta.get("finished"):
            out.append((os.path.getmtime(j), meta.get("description") or meta.get("agentType") or "subagente", j))
    return [(d, j) for _, d, j in sorted(out, reverse=True)]


def chats(sts):
    """Los chats de los workspaces (bk-<proyecto>, bk-<proyecto>-2…): {sesión: (pane, nombre, wid)}.
    Con Herdr: las terminales con bk.kind=chat, por su nombre (<proyecto>, o <máquina>/<proyecto> si corre en otra)."""
    out = {}
    if backend() == "orca":
        for h, e in or_terms("chat"):
            out.setdefault(e["win"], (h, e.get("name") or "", ""))
        return out
    if backend() == "herdr":
        for addr, labels in hc_terms("chat"):
            m = addr.split("/", 1)[0] if "/" in addr else ""
            k = f"{m}/{labels['bk.win']}" if m else labels["bk.win"]
            out.setdefault(k, (addr, labels.get("bk.name", ""), ""))
        return out
    raw = sh("tmux", "list-sessions", "-F", "#{session_name}")
    for ws in raw.split():
        if not ws.startswith("bk"):
            continue
        name = sh("tmux", "show-options", "-qv", "-t", ws, "@bk_name").strip()
        wid = sh("tmux", "show-options", "-qv", "-t", f"={ws}:", "@bk_id").strip()
        pane = ""
        for l in sh("tmux", "list-panes", "-t", f"{ws}:main", "-F", "#{pane_id}\t#{pane_start_command}\t#{pane_title}").splitlines():
            pid, start, title = (l.split("\t") + ["", ""])[:3]
            if "bk rail" in start or "bk sidebar" in start:
                continue
            pane = pid
            break
        # si un agente está de visita en el lugar del chat, el chat está en la sesión de agentes (@bk_ws)
        if sh("tmux", "show-options", "-wqv", "-t", f"{ws}:main", "@bk_guest").strip():
            for l in sh("tmux", "list-panes", "-s", "-t", SESSION, "-F", "#{pane_id}\t#{@bk_ws}").splitlines():
                pid, w = (l.split("\t") + [""])[:2]
                if w == ws:
                    pane = pid
        if pane:
            out[ws] = (pane, name, wid)
    return out


# ---------- agentes ----------
def windows():
    """{ventana: pane del agente}. Si el agente está de visita en un workspace (alt+shift+N), su pane real.
    Con Herdr: las terminales con bk.kind=agent, por bk.win (<máquina>/<bk.win> si es de otra máquina)."""
    out = {}
    if backend() == "orca":
        for h, e in or_terms("agent"):
            out.setdefault(e["win"], h)
        return out
    if backend() == "herdr":
        for addr, labels in hc_terms("agent"):
            m = addr.split("/", 1)[0] if "/" in addr else ""
            k = f"{m}/{labels['bk.win']}" if m else labels["bk.win"]
            out.setdefault(k, addr)
        return out
    raw = sh("tmux", "list-panes", "-s", "-t", SESSION, "-F", "#{window_name}\t#{pane_id}\t#{@bk_ws}")
    for line in raw.splitlines():
        parts = line.split("\t")
        if len(parts) < 2 or parts[0] in out:
            continue
        win, pane, ws = parts[0], parts[1], (parts[2] if len(parts) > 2 else "")
        if ws:
            guest = sh("tmux", "show-options", "-wqv", "-t", f"{ws}:main", "@bk_guest").strip()
            pane = guest or pane
        out[win] = pane
    return out


def local_states():
    """{pane: estado} de los archivos del hook de esta máquina."""
    out = {}
    try:
        names = os.listdir(STATE_DIR)
    except OSError:
        return out
    for n in names:
        if not n.endswith(".json"):
            continue
        try:
            st = json.load(open(os.path.join(STATE_DIR, n)))
        except (OSError, ValueError):
            continue
        st["_file"] = n
        st["_sid"] = n[:-5]
        p = st.get("pane") or ""
        if p and (p not in out or st.get("ts", 0) > out[p].get("ts", 0)):
            out[p] = st
    return out


# ---------- otras máquinas de Herdr (hc machine) ----------
# Las terminales de otra máquina ya se ven desde acá (hc ls las trae con la dirección <máquina>/<t>), pero el
# estado lo anota el hook de allá, en archivos de allá y con el pane sin la máquina (t9). Se le piden con
# `hc exec --on <máquina> bk _states` y se suman como <máquina>/t9. Lo que depende de otros archivos de esa
# máquina (títulos de issue, subagentes, tareas, la cola de bk say) queda vacío.
REMOTE = os.path.join(os.environ.get("BK_CACHE_DIR", os.path.expanduser("~/.cache/bk")), "remote-states.json")
REMOTE_TTL = float(os.environ.get("BK_REMOTE_TTL", "5"))    # segundos que vale lo que respondió una máquina
REMOTE_RETRY = 30                                           # y lo que se espera para insistirle a una que no respondió
REMOTE_TIMEOUT = os.environ.get("BK_REMOTE_TIMEOUT", "4")   # segundos: una máquina colgada no frena la barra


def machines():
    """Las otras máquinas de Herdr conectadas ahora."""
    try:
        ms = json.loads(sh(HC, "machine", "ls", "--json") or "{}").get("machines") or []
    except ValueError:
        return []
    return [m["name"] for m in ms if m.get("name") and m.get("state") == "connected"]


def _remote_ask(m, now):
    """Los estados de la máquina m. Sin sh(): que una remota no responda no dice que el Herdr de acá esté colgado."""
    try:
        r = subprocess.run([HC, "exec", "--on", m, "--timeout", REMOTE_TIMEOUT, "bk", "_states"],
                           capture_output=True, text=True, timeout=float(REMOTE_TIMEOUT) + 2)
        got = json.loads(r.stdout)
        return {"at": now, "ok": True, "states": [s for s in got if isinstance(s, dict)]}
    except (ValueError, TypeError, OSError, subprocess.TimeoutExpired):   # apagada, sin bk o respondió otra cosa
        return {"at": now, "ok": False, "states": []}


def remote_states():
    """{<máquina>/<pane>: estado} de las otras máquinas, con una caché corta por máquina."""
    if backend() != "herdr" or os.environ.get("BK_REMOTE") == "0":
        return {}
    try:
        cache = json.load(open(REMOTE))
    except (OSError, ValueError):
        cache = {}
    if not isinstance(cache, dict):   # un archivo pisado a mano o a medio escribir no rompe bk ls
        cache = {}
    cache = {k: v for k, v in cache.items() if isinstance(v, dict)}
    out, now = {}, time.time()
    ms = machines()
    def fresh(c):
        at = c.get("at") if isinstance(c.get("at"), (int, float)) else 0
        return now - at < (REMOTE_TTL if c.get("ok") else min(REMOTE_RETRY, REMOTE_TTL * 6))
    due = [m for m in ms if not cache.get(m) or not fresh(cache[m])]
    if due:   # a la vez: dos máquinas colgadas no suman dos esperas (pasaban los 8 s que esperan los mods)
        with ThreadPoolExecutor(max_workers=min(len(due), 8)) as pool:
            for m, c in zip(due, pool.map(lambda m: _remote_ask(m, now), due)):
                cache[m] = c
    dirty = bool(due)
    for m in ms:
        c = cache.get(m) or {}
        for st in c.get("states") or []:
            if not isinstance(st, dict):
                continue
            p = st.get("pane") or ""
            if p and "/" not in p:
                st = dict(st, pane=f"{m}/{p}", _machine=m)
                if st["pane"] not in out or st.get("ts", 0) > out[st["pane"]].get("ts", 0):
                    out[st["pane"]] = st
    if dirty:
        try:
            os.makedirs(os.path.dirname(REMOTE), exist_ok=True)
            tmp = f"{REMOTE}.{os.getpid()}"
            json.dump(cache, open(tmp, "w"), ensure_ascii=False)
            os.replace(tmp, REMOTE)
        except OSError:
            pass
    return out


def states():
    """{pane: estado}: los de esta máquina y, con Herdr, los de las otras (pane <máquina>/<t>)."""
    out = local_states()
    out.update(remote_states())
    return out


def task_by_window():
    """{ventana: tarea}: la tarea activa de cada ventana o, si no hay, la última que terminó ahí."""
    out = {}
    try:
        ts = TK.tasks()
    except Exception:   # una carpeta de tareas rota no puede romper bk ls ni el riel
        return out
    for t in ts:
        w = t.get("window")
        if not w:
            continue
        # activa primero; después la vigente (no una guardada aparte como <id>~<fecha>); después la más nueva
        def key(x):
            return (x.get("status") in TK.ACTIVE, "~" not in os.path.basename(x.get("dir", "")), x.get("created", ""))
        if w not in out or key(t) > key(out[w]):
            out[w] = t
    return out


def queued(t):
    """Cuántos bk say esperan a que el agente termine el turno."""
    try:
        with open(os.path.join(t["dir"], "queue.jsonl")) as f:
            return sum(1 for ln in f if ln.strip())
    except (OSError, KeyError):
        return 0


def task_note(t):
    """(glifo, texto) de una tarea terminada, o None si sigue activa."""
    st, r = (t or {}).get("status"), (t or {}).get("result") or {}
    if st == "completed":
        return ("✓", f"cerró con PR #{r['pr']}") if r.get("pr") else ("✓", "review con bloqueantes")
    if st == "failed":
        return ("✕", f"{r.get('kind', 'falló')}: {short(r.get('reason', ''), 40)}".rstrip(": "))
    if st == "incomplete":
        return ("⚠", "terminó sin bk done")
    if st == "cancelled":
        return ("✕", "cancelada")
    return None


def pane_state_of(pane):
    """Estado fresco de una terminal: local o <máquina>/<t> (para que bk say sepa si trabaja ahora)."""
    if "/" not in (pane or ""):
        return (local_states().get(pane) or {}).get("state", "")
    if backend() != "herdr" or os.environ.get("BK_REMOTE") == "0":
        return ""
    m, sub = pane.split("/", 1)
    if m not in machines():
        return ""
    c = _remote_ask(m, time.time())
    try:
        cache = json.load(open(REMOTE))
        if not isinstance(cache, dict):
            cache = {}
    except (OSError, ValueError):
        cache = {}
    cache[m] = c
    try:
        os.makedirs(os.path.dirname(REMOTE), exist_ok=True)
        tmp = f"{REMOTE}.{os.getpid()}"
        json.dump(cache, open(tmp, "w"), ensure_ascii=False)
        os.replace(tmp, REMOTE)
    except OSError:
        pass
    best = None
    for st in c.get("states") or []:
        if isinstance(st, dict) and st.get("pane") == sub:
            if best is None or st.get("ts", 0) >= best.get("ts", 0):
                best = st
    return (best or {}).get("state", "")


def gather(fetch_titles=True, look=True, chats_too=True):
    """Lista de agentes de la sesión `agents` (y otras máquinas de Herdr), con lo necesario para nombrarlos."""
    if backend() == "orca":   # cada refresco (bk monitor) vuelve a preguntarle a Orca, también si la vez anterior no respondió
        _OR_LIVE.clear()
        _HC_HUNG.clear()
    titles, sts, now, tks = load_titles(), states(), time.time(), task_by_window()
    conn = set(machines()) if backend() == "herdr" and os.environ.get("BK_REMOTE") != "0" else set()
    out = []
    for key, pane in windows().items():
        machine = pane_machine(pane)
        win = key.split("/", 1)[1] if machine and "/" in key else key
        target = f"{machine}/{win}" if machine else win
        lab = _HC_LABELS.get(pane, {}) if backend() in ("herdr", "orca") else {}
        st = sts.get(pane, {})
        m = WIN_RE.match(win)
        kind, num = (m.group(1), m.group(2)) if m else ("", "")
        ref = (st.get("ref") or lab.get("bk.ref") or "").lstrip("#")
        cwd = st.get("cwd") or pane_cwd(pane)
        # el título del número de la ventana (pr241 → PR #241; f240 → PR #240; i218 → issue #218)
        title = title_for(cwd, num or ref, titles, fetch_titles)
        pr = num if kind in ("pr", "f") else (pr_of_branch(cwd, titles, fetch_titles) if kind == "i" and not machine else "")
        state = st.get("state", "")
        why = ""
        if state == "waiting":
            why = {"question": "te pregunta", "permission": "pide permiso"}.get(st.get("wait"), "") \
                or ("confiar en la carpeta" if st.get("tool") == "confianza" else "te espera")
        elif st.get("phase") == "plan_pending" and state in ("done", "idle"):
            why = "plan esperando tu sí"
        can_look = look and (not machine or machine in conn)
        q = last_question(pane) if can_look and (why or state in ("done", "idle")) else ""
        if state in ("done", "idle") and not why and q:
            why = "te pregunta"
        tk = None if machine else tks.get(win)
        if task_note(tk):   # su tarea ya cerró: no puede estar preguntándote nada (un estado viejo del pane)
            why, q = "", ""
        out.append({
            "win": win, "target": target, "machine": machine, "hid": str(lab.get("bk.id") or ""),
            "pane": pane, "kind": kind, "num": num, "ref": ref, "pr": pr, "title": title,
            "role": st.get("role") or lab.get("bk.role", ""),
            "model": re.sub(r"^claude-|-\d{8}$", "", st.get("model") or ""),
            "state": state, "asks": bool(why), "why": why, "question": q if why else "",
            "mins": int((now - st.get("ts", now)) // 60) if st else 0,
            "project": project_label(cwd),
            "task": (tk or {}).get("status", ""), "note": (task_note(tk) or ("", ""))[1],
            "queued": queued(tk) if tk else 0,
        })
    for a in out:
        a["subs"] = [] if a["machine"] else subagents(sts.get(a["pane"], {}).get("_sid"))
    if chats_too:
        for key, (pane, name, wid) in chats(sts).items():
            machine = pane_machine(pane)
            ws = key.split("/", 1)[1] if machine and "/" in key else key
            target = f"chat:{machine}/{ws}" if machine else f"chat:{ws}"
            lab = _HC_LABELS.get(pane, {}) if backend() in ("herdr", "orca") else {}
            st = sts.get(pane, {})
            state = st.get("state", "")
            why = ""
            if state == "waiting":
                why = {"question": "te pregunta", "permission": "pide permiso"}.get(st.get("wait"), "te espera")
            title = name or ("" if machine else session_title(st.get("_sid")))
            out.append({
                "win": "chat:" + ws, "target": target, "machine": machine, "hid": str(lab.get("bk.id") or ""),
                "pane": pane, "kind": "chat", "num": "", "ref": "", "pr": "",
                "title": title, "ws": ws, "short": ws[3:] if ws.startswith("bk-") else ws, "id": wid,
                "role": "chat", "model": "", "state": state, "asks": bool(why), "why": why, "question": "",
                "mins": int((now - st.get("ts", now)) // 60) if st else 0,
                "project": project_label(st.get("cwd") or pane_cwd(pane)),
                "subs": [] if machine else subagents(st.get("_sid")),
            })
    out.sort(key=lambda a: (a["kind"] == "chat", not a["asks"], a["mins"]))
    return out


def project_label(cwd):
    p = (cwd or "").rstrip("/").split("/")
    if len(p) >= 2 and p[-2].endswith("-wt"):
        return f"{p[-2][:-3]}#{p[-1]}"
    return p[-1] if p else ""


def short(s, n):
    s = " ".join((s or "").split())
    return s if len(s) <= n else s[: n - 1] + "…"


def label(a, width=46):
    """`#240 Agregar las reglas de DDD…` (o el proyecto si no hay número; el nombre si es un chat)."""
    if a["kind"] == "chat":
        return short(a["title"] or "(sin nombre: /rename o bk name)", width)
    n = a["num"] or a["ref"]
    t = a["title"] or a["project"]
    pr = f" (PR #{a['pr']})" if a.get("pr") and a["pr"] != n else ""
    return short((f"#{n}{pr} " if n else "") + t, width)


def line(a, i=None, color=True):
    key = ("permission" if a["why"] == "pide permiso" else "question") if a["asks"] else (a["state"] or "none")
    mark, _, tcol = G.state_ansi(key)   # glifo y color de gentle.STATES, los mismos que en la tira
    if a["asks"]:
        status = a["why"] + (f": «{short(a['question'], 60)}»" if a["question"] else "")
    else:
        status = {"working": "trabajando", "background": "en segundo plano", "done": "listo",
                  "idle": "libre"}.get(a["state"], a["state"]) + f" {a['mins']}m" if a["state"] else "sin estado"
        if a.get("note"):   # la tarea ya cerró: eso es lo que importa, no el estado del pane
            status = a["note"]
    if a.get("queued"):
        status += f" · {a['queued']} en cola"
    num = f"{i:>2}  " if i is not None else ""
    name = a["short"] if a["kind"] == "chat" else a["win"]
    tag = f"{a['id']} " if a.get("id") else ""   # el número fijo del workspace (el de la tira y alt+N)
    if len(tag + name) > 14:   # el final distingue: barrilete-workspace-2 → …workspace-2
        name = "…" + name[-(13 - len(tag)):]
    name = tag + name
    mach = short(a.get("machine") or "local", 12)
    if a["kind"] == "chat" and not a["asks"]:
        mark = "◇"
    if not color:
        return f"{num}{mark} {name:<14} {mach:<12} {label(a):<46}  {status}"
    col = tcol
    return f"{BOLD}{num}{R}{col}{mark}{R} {BOLD}{name:<14}{R} {DIM}{mach:<12}{R} {label(a):<46}  {col}{status}{R}"


def sub_lines(a, color=True):
    """Los subagentes vivos de un agente o chat, debajo de él (no se les escribe: bk sub <palabra> los sigue)."""
    return [(f"  {DIM}└ {short(d, 60)}{R}" if color else f"  └ {short(d, 60)}") for d, _ in a.get("subs", [])]


# ---------- elegir ----------
def _match_pool(pool, q):
    if q.isdigit() and len(q) <= 2:
        by_id = [a for a in pool if (a.get("hid") or a.get("id")) == q]
        if by_id:
            return by_id
    exact = [a for a in pool if q in (a["win"], a.get("ws"), a.get("short"))]
    if exact:
        return exact
    n = q.lstrip("#")
    if n.isdigit():
        return [a for a in pool if n in (a["num"], a["ref"], a["pr"])]
    f = fold(q)
    return [a for a in pool
            if any(f in fold(a.get(k) or "") for k in ("title", "win", "project", "question"))
            or f in fold(a.get("machine") or "local")]


def match(agents, q):
    """Agentes que corresponden a <q>: <máquina>/<n|nombre>, nombre exacto, número (fijo o issue) o palabra."""
    by_pane = [a for a in agents if a.get("pane") == q]
    if by_pane:
        return by_pane
    if "/" in q:
        m_part, sub = q.split("/", 1)
        sub = sub.strip()
        if not sub:
            return []
        pool = [a for a in agents if (not a.get("machine") if m_part == "local" else a.get("machine") == m_part)]
        return _match_pool(pool, sub) if pool else []
    return _match_pool(agents, q)


def prefer_asking(cands):
    if len({a.get("machine", "") for a in cands}) > 1:   # mismo nombre en dos máquinas: siempre preguntar cuál
        return cands
    asking = [a for a in cands if a["asks"]]
    return asking if len(asking) == 1 else cands


def target_of(a):
    return a.get("target") or a["win"]


def tty_ok():
    """Hay alguien en una terminal para elegir (no desde `!` en un chat, ni en un script)."""
    try:
        return os.isatty(sys.stdin.fileno()) and os.isatty(sys.stderr.fileno())
    except (OSError, ValueError):
        return False


def pick(agents, prompt="¿a quién?"):
    """Selector simple en /dev/tty: número o texto para filtrar. Devuelve el agente o None."""
    try:   # lectura y escritura por separado: "r+" en texto falla en una tty (no es seekable)
        tin, tty = open("/dev/tty"), open("/dev/tty", "w")
    except OSError:
        return None
    shown = agents
    while True:
        tty.write("\n")
        for i, a in enumerate(shown, 1):
            tty.write(line(a, i, color=True) + "\n")
        tty.write(f"\n{prompt} número o palabra (enter cancela) › ")
        tty.flush()
        ans = tin.readline().strip()
        if not ans:
            return None
        # 1–2 cifras: el número de la lista; más largo (218, #240): el issue o PR
        if ans.isdigit() and len(ans) <= 2 and 1 <= int(ans) <= len(shown):
            return shown[int(ans) - 1]
        got = match(shown, ans) or match(agents, ans)
        if len(got) == 1:
            return got[0]
        shown = got or agents
        if not got:
            tty.write(f"nada con «{ans}»\n")


def explain(cands, why, hint):
    sys.stderr.write(f"bk: {why}\n")
    for a in cands:
        sys.stderr.write("  " + line(a, color=False) + "\n")
    sys.stderr.write(hint + "\n")


def main():
    args = sys.argv[1:]
    cmd = args[0] if args else "list"

    if cmd == "list":
        agents = gather()
        if not agents:
            print("sin agentes")
            return
        tty = sys.stdout.isatty()
        shown_chat = False
        for a in agents:
            if a["kind"] == "chat" and not shown_chat:
                print(f"{DIM}chats{R}" if tty else "chats")
                shown_chat = True
            print(line(a, color=tty))
            for l in sub_lines(a, tty):
                print(l)
        return

    if cmd == "subs":   # bk sub <palabra>: el transcript del subagente que coincide
        q = fold(" ".join(args[1:]))
        found = [(d, j) for a in gather(fetch_titles=False, look=False) for d, j in a["subs"] if q in fold(d)]
        if len(found) == 1:
            print(found[0][1])
            return
        sys.stderr.write(("bk: «%s» corresponde a %d subagentes:\n" % (q, len(found)) if found else
                          "bk: no hay un subagente vivo con «%s». Los vivos:\n" % q))
        for a in gather(fetch_titles=False, look=False):
            for d, _ in (found and [(d, j) for d, j in a["subs"] if (d, j) in found]) or a["subs"]:
                sys.stderr.write(f"  └ {short(d, 70)}   (de {a.get('short') or a['win']})\n")
        sys.exit(3 if found else 4)

    if cmd == "states":   # bk _states: los de esta máquina, para la que pregunta por hc exec --on
        print(json.dumps(list(local_states().values()), ensure_ascii=False))
        return

    if cmd == "all-states":   # bk ls --all: los de esta máquina y las remotas de Herdr
        print(json.dumps(list(states().values()), ensure_ascii=False))
        return

    if cmd == "state":   # estado fresco de una terminal (local o <máquina>/<t>)
        pane = args[1] if len(args) > 1 else ""
        st = pane_state_of(pane)
        if st:
            print(st)
        return

    if cmd == "warm":   # llenar la cache de títulos (lo corre bk después de lanzar un agente)
        gather(fetch_titles=True, look=False)
        return

    if cmd == "waiting":
        agents = [a for a in gather() if a["asks"]]
        if "--json" in args:
            print(json.dumps([{k: a[k] for k in ("win", "why", "question", "role", "num", "ref", "title", "project")}
                              for a in agents], ensure_ascii=False))
        else:
            for a in agents:
                print(line(a, color=sys.stdout.isatty()))
        return

    agents = gather()
    if not agents:
        sys.stderr.write("bk: no hay agentes (bk ls)\n")
        sys.exit(4)

    if cmd == "pick":
        a = pick(agents)
        if not a:
            sys.exit(4)
        print(target_of(a))
        return

    if cmd == "auto":   # solo agentes: un chat tuyo no se elige solo
        agents = [a for a in agents if a["kind"] != "chat"]
        asking = [a for a in agents if a["asks"]]
        if len(asking) == 1:
            print(target_of(asking[0]))
            return
        if tty_ok():
            a = pick(asking or agents, "¿a quién le escribís?")
            if a:
                print(target_of(a))
                return
            sys.exit(4)
        if not asking:
            explain(agents, "ningún agente te está esperando; decí a cuál:", 'bk say <nombre, número o palabra> "mensaje"')
        else:
            explain(asking, f"te esperan {len(asking)}; decí a cuál:", 'bk say <nombre, número o palabra> "mensaje"')
        sys.exit(3)

    if cmd == "resolve":
        q = " ".join(args[1:]).strip()
        cands = prefer_asking(match(agents, q)) if q else []
        if len(cands) == 1:
            print(target_of(cands[0]))
            return
        if tty_ok():
            a = pick(cands or agents, f"«{q}» no alcanza:" if cands else f"no encontré «{q}»:")
            if a:
                print(target_of(a))
                return
            sys.exit(4)
        if cands:
            if len({a.get("machine", "") for a in cands}) > 1:
                ex_a = next((a for a in cands if a.get("machine")), cands[0])
                ex_w = ex_a["short"] if ex_a["kind"] == "chat" else ex_a["win"]
                hint = f"usá <máquina>/<agente> (por ejemplo {ex_a.get('machine') or 'local'}/{ex_w})"
            else:
                hint = "usá el nombre de la ventana (la primera columna)"
            explain(cands, f"«{q}» corresponde a {len(cands)} agentes:", hint)
            sys.exit(3)
        explain(agents, f"no encontré un agente para «{q}». Los que hay:", "")
        sys.exit(4)

    sys.stderr.write(__doc__)
    sys.exit(2)


if __name__ == "__main__":
    main()
