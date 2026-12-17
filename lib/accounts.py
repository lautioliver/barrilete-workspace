#!/usr/bin/env python3
"""bk account: cuentas de Claude Code o Codex por sesión, sin perder las conversaciones.

Cada cuenta es una carpeta de config propia (CLAUDE_CONFIG_DIR o CODEX_HOME) en
${BK_ACCOUNTS_DIR:-${XDG_STATE_HOME:-~/.local/state}/bk/accounts}/<nombre>. Lo compartido (las
conversaciones, settings, skills, hooks…) es un symlink a la carpeta principal; lo propio de cada cuenta
son las credenciales (Claude Code las guarda en el llavero con un sufijo por carpeta) y .claude.json.
La cuenta "default" es la de siempre (~/.claude, ~/.codex) y no tiene carpeta.

  accounts.py list [--json] [--space <espacio>]   las cuentas, con su proveedor, su mail, si tienen sesión
                                         iniciada y (con --space) si es la que usa ese espacio
  accounts.py new <claude|codex> [nombre]  crear la carpeta (el login lo hace bk). Sin nombre: claude-2, claude-3…
  accounts.py provider <nombre>          claude | codex (default: vacío)
  accounts.py env <nombre>               VAR=valor para lanzar con esa cuenta (repara los symlinks)
  accounts.py email [nombre]             el mail de esa cuenta (sin nombre: la de siempre de Claude)
  accounts.py space <espacio> <claude|codex>       en Herdr: la cuenta que eligió ese espacio (vacío: la de siempre)
  accounts.py space-use <espacio> <nombre> [prov]  en Herdr: elegirla para ese espacio (default: volver a la de siempre)
  accounts.py global <claude|codex>                la cuenta de toda la máquina (vacío: la de siempre)
  accounts.py global-use <nombre> [prov]           elegirla para toda la máquina (el panel Cuentas, como Orca): borra
                                                   la que había elegido cada espacio para esa IA. Claude, con el llavero
                                                   de macOS: pone sus credenciales en ~/.claude y los Claude abiertos
                                                   cambian al instante (ver swap_claude)
  accounts.py live <claude|codex>                  la cuenta que está hoy en ~/.claude (default: la de siempre)
  accounts.py live-reload                          vuelve a poner en ~/.claude el token de la que está ahí (después
                                                   de rehacer su login)
"""
import getpass
import hashlib
import json
import os
import re
import subprocess
import sys

HOME = os.path.expanduser("~")
STATE = os.environ.get("XDG_STATE_HOME") or os.path.join(HOME, ".local", "state")
ROOT = os.environ.get("BK_ACCOUNTS_DIR") or os.path.join(STATE, "bk", "accounts")
MAIN = {"claude": os.environ.get("BK_CLAUDE_MAIN") or os.path.join(HOME, ".claude"),
        "codex": os.environ.get("BK_CODEX_MAIN") or os.path.join(HOME, ".codex")}
VAR = {"claude": "CLAUDE_CONFIG_DIR", "codex": "CODEX_HOME"}
# Lo que comparten todas las cuentas de un proveedor. Las carpetas marcadas con / se crean en la
# principal si faltan (projects/: sin ella, una cuenta nueva escribiría sus conversaciones aparte).
SHARED = {
    "claude": ["projects/", "settings.json", "CLAUDE.md", "barrilete-lessons.md", "skills", "plugins",
               "hooks", "agents", "commands", "output-styles", "history.jsonl", "file-history", "todos",
               "plans", "shell-snapshots", "session-env", "keybindings.json"],
    "codex": ["sessions/", "config.toml", "AGENTS.md", "hooks.json", "rules", "prompts", "history.jsonl",
              "bk-orquestador.config.toml", "bk-implementador.config.toml", "bk-liviano.config.toml"],
}
# De ~/.claude.json, lo que no es de la cuenta: proyectos confiados, MCP del usuario, tema.
SEED_KEYS = ("projects", "mcpServers", "theme")
NAME = re.compile(r"^[a-z0-9][a-z0-9-]{0,30}$")
# Con Herdr no hay sesión de tmux donde anotar la cuenta (bk account use): va por espacio, que es el proyecto
SPACES = os.path.join(ROOT, ".espacios.json")
# La cuenta de toda la máquina, por IA (bk account use --global): la usa lo que no eligió otra
GLOBAL = os.path.join(ROOT, ".global.json")
# Cambio al instante (Claude, como Orca): cuál cuenta está hoy en ~/.claude, y dónde queda guardada la de siempre
# mientras otra ocupa su lugar (su token en el llavero, su oauthAccount en un JSON)
LIVE = os.path.join(ROOT, ".live.json")
DEFAULT_SLOT = "bk-cuenta-default-claude"
DEFAULT_JSON = os.path.join(ROOT, ".default-claude.json")
# La entrada del llavero de Claude Code: sin CLAUDE_CONFIG_DIR, esta; con una carpeta, con sufijo sha256(carpeta)[:8]
KC_SERVICE = "Claude Code-credentials"


def die(msg):
    print(f"bk account: {msg}", file=sys.stderr)
    sys.exit(1)


def path(name):
    return os.path.join(ROOT, name)


def provider(name):
    try:
        with open(os.path.join(path(name), "proveedor")) as f:
            return f.read().strip()
    except OSError:
        return ""


def email(name, prov=None):
    """El mail de la cuenta con ese nombre (default o vacío: la de siempre de prov, Claude si no se dice), leído de
    sus archivos sin preguntarle al CLI: Claude, de .claude.json (oauthAccount.emailAddress); Codex, del id_token de
    auth.json (solo el campo email). None si no tiene sesión iniciada o no existe. Barato: la barra lo pide cada 10 s."""
    if name in (None, "", "default"):
        prov, d = prov or "claude", None
    else:
        prov, d = provider(name), path(name)
    if prov == "codex":
        return codex_email(os.path.join(d or MAIN["codex"], "auth.json"))
    if prov != "claude":
        return None
    # Si otra cuenta ocupa ~/.claude (cambio al instante), la de siempre quedó guardada aparte
    f = os.path.join(d, ".claude.json") if d else (DEFAULT_JSON if live_of("claude") != "default" else main_claude_json())
    try:
        with open(f, encoding="utf-8") as fh:
            acct = json.load(fh).get("oauthAccount") or {}
    except (OSError, ValueError, AttributeError):
        return None
    e = acct.get("emailAddress") if isinstance(acct, dict) else None
    return e.strip() if isinstance(e, str) and "@" in e else None


def codex_email(f):
    import base64
    try:
        with open(f, encoding="utf-8") as fh:
            tok = ((json.load(fh).get("tokens") or {}).get("id_token") or "").split(".")
        body = tok[1] + "=" * (-len(tok[1]) % 4)
        e = json.loads(base64.urlsafe_b64decode(body)).get("email")
    except (OSError, ValueError, AttributeError, IndexError, TypeError):
        return None
    return e.strip() if isinstance(e, str) and "@" in e else None


def free_name(prov):
    """El primer nombre libre para una cuenta nueva sin nombre: claude-2, claude-3… (la de siempre es la 1)."""
    n = 2
    while os.path.exists(path(f"{prov}-{n}")):
        n += 1
    return f"{prov}-{n}"


def names():
    try:
        return sorted(n for n in os.listdir(ROOT) if provider(n))
    except OSError:
        return []


def link_shared(name):
    """Crea los symlinks que falten (si la principal ganó algo nuevo, la cuenta lo ve). Nunca pisa
    un archivo real de la cuenta: si existe y no es symlink, lo deja."""
    prov, d = provider(name), path(name)
    for item in SHARED[prov]:
        is_dir = item.endswith("/")
        item = item.rstrip("/")
        src, dst = os.path.join(MAIN[prov], item), os.path.join(d, item)
        if is_dir:
            os.makedirs(src, exist_ok=True)
        if not os.path.lexists(src) or os.path.lexists(dst):
            continue
        os.symlink(src, dst)


def seed_claude_json(d):
    main = os.environ.get("BK_CLAUDE_JSON") or os.path.join(HOME, ".claude.json")
    try:
        with open(main) as f:
            data = json.load(f)
    except (OSError, ValueError):
        data = {}
    seed = {k: data[k] for k in SEED_KEYS if k in data}
    fd = os.open(os.path.join(d, ".claude.json"), os.O_WRONLY | os.O_CREAT | os.O_EXCL, 0o600)
    with os.fdopen(fd, "w") as f:
        json.dump(seed, f, indent=2)


def new(prov, name=""):
    if prov not in VAR:
        die(f"proveedor desconocido: {prov} (claude | codex)")
    name = name or free_name(prov)
    if name == "default" or not NAME.match(name):
        die(f"nombre inválido: {name!r} (minúsculas, números y guiones; 'default' es la de siempre)")
    d = path(name)
    if os.path.exists(d):
        die(f"ya existe la cuenta {name} ({provider(name) or '?'}): {d}")
    os.makedirs(d, mode=0o700)
    with open(os.path.join(d, "proveedor"), "w") as f:
        f.write(prov + "\n")
    if prov == "claude":
        seed_claude_json(d)
    link_shared(name)
    print(d)


def env(name):
    if name in ("", "default"):
        return
    prov = provider(name)
    if not prov:
        die(f"no existe la cuenta {name} (bk account)")
    link_shared(name)
    print(f"{VAR[prov]}={path(name)}")


def status(prov, d):
    """(sesión iniciada, quién). Lo pregunta al CLI con la carpeta de la cuenta."""
    e = dict(os.environ)
    e.pop("CLAUDE_CONFIG_DIR", None)
    e.pop("CODEX_HOME", None)
    if d:
        e[VAR[prov]] = d
    try:
        if prov == "claude":
            r = subprocess.run(["claude", "auth", "status"], env=e, capture_output=True, text=True, timeout=15)
            j = json.loads(r.stdout or "{}")
            return bool(j.get("loggedIn")), j.get("email") or j.get("authMethod") or ""
        r = subprocess.run(["codex", "login", "status"], env=e, capture_output=True, text=True, timeout=15)
        out = (r.stdout + r.stderr).strip().splitlines()
        return r.returncode == 0, (out[0] if out else "")
    except FileNotFoundError:
        return False, f"{prov} no está instalado"
    except (subprocess.TimeoutExpired, ValueError):
        return False, "?"


def listing(as_json, sp=""):
    rows = [{"name": "default", "provider": p, "dir": MAIN[p]} for p in ("claude", "codex")]
    rows += [{"name": n, "provider": provider(n), "dir": path(n)} for n in names()]
    # En paralelo: cada status le pregunta al CLI y el panel Cuentas espera la lista entera
    from concurrent.futures import ThreadPoolExecutor
    with ThreadPoolExecutor(max_workers=8) as ex:
        got = list(ex.map(lambda r: status(r["provider"], None if r["name"] == "default" else r["dir"]), rows))
    if live_of("claude") != "default":
        # ~/.claude tiene otra cuenta: la de siempre está guardada aparte (su sesión, la que se guardó)
        e = json_email(read_json(DEFAULT_JSON))
        got[0] = (bool(e), e or "")
    mine = spaces().get(sp, {}) if sp else {}
    mine = mine if isinstance(mine, dict) else {}
    using = {p: (mine.get(p) if mine.get(p) and provider(mine.get(p)) == p else global_of(p) or "default") for p in VAR}
    for r, (logged, who) in zip(rows, got):
        r["logged_in"], r["who"], r["email"] = logged, who, email(r["name"], r["provider"])
        r["active"] = using[r["provider"]] == r["name"]
    if as_json:
        print(json.dumps(rows, ensure_ascii=False))
        return
    for r in rows:
        mark = "●" if r["logged_in"] else "○"
        print(f"{mark} {r['name']:<14} {r['provider']:<7} {r['who'] or 'sin sesión'}{'  ← en uso' if r['active'] else ''}")


def spaces():
    try:
        with open(SPACES) as f:
            d = json.load(f)
        return d if isinstance(d, dict) else {}
    except (OSError, ValueError):
        return {}


def space(sp, prov):
    v = spaces().get(sp, {})
    name = v.get(prov, "") if isinstance(v, dict) else ""
    print(name if name and provider(name) == prov else "")


def space_use(sp, name, only=""):
    d = spaces()
    cur = d.get(sp) if isinstance(d.get(sp), dict) else {}
    if name == "default":
        for p in ([only] if only else list(VAR)):
            cur.pop(p, None)
    else:
        prov = provider(name)
        if not prov:
            die(f"no existe la cuenta {name} (bk account)")
        cur[prov] = name
    if cur:
        d[sp] = cur
    else:
        d.pop(sp, None)
    os.makedirs(ROOT, exist_ok=True)
    tmp = f"{SPACES}.{os.getpid()}"
    with open(tmp, "w") as f:
        json.dump(d, f, indent=2, ensure_ascii=False)
    os.replace(tmp, SPACES)


def save_json(f, d):
    os.makedirs(ROOT, exist_ok=True)
    tmp = f"{f}.{os.getpid()}"
    with open(tmp, "w") as fh:
        json.dump(d, fh, indent=2, ensure_ascii=False)
    os.replace(tmp, f)


def globals_():
    try:
        with open(GLOBAL) as f:
            d = json.load(f)
        return d if isinstance(d, dict) else {}
    except (OSError, ValueError):
        return {}


def global_of(prov):
    name = globals_().get(prov, "")
    return name if isinstance(name, str) and name and provider(name) == prov else ""


def global_use(name, only=""):
    """La cuenta para toda la máquina. Para que valga en todos lados, cada espacio deja de tener la suya de esa IA."""
    if name == "default":
        provs = [only] if only else list(VAR)
    else:
        prov = provider(name)
        if not prov:
            die(f"no existe la cuenta {name} (bk account)")
        provs = [prov]
    if "claude" in provs and kc_ok():
        swap_claude(name)
    g = globals_()
    for p in provs:
        if name == "default":
            g.pop(p, None)
        else:
            g[p] = name
    save_json(GLOBAL, g)
    d = spaces()
    for sp in list(d):
        if isinstance(d[sp], dict):
            for p in provs:
                d[sp].pop(p, None)
        if not d[sp]:
            d.pop(sp)
    if os.path.exists(SPACES):
        save_json(SPACES, d)


# ---------- cambio al instante (Claude) ----------
# Claude Code lee sus credenciales del llavero cada vez que las necesita: si cambia la entrada de ~/.claude, un Claude
# abierto sigue con la cuenta nueva sin relanzarse (misma conversación). Por eso la cuenta global de Claude no es una
# carpeta aparte: se copian su token y su oauthAccount a ~/.claude, y la que estaba se guarda de vuelta en su lugar
# (Claude renueva el token mientras corre: el guardado es el bueno). Sin llavero (otra máquina), como antes.

def kc_user():
    return os.environ.get("USER") or getpass.getuser()


def kc_ok():
    try:
        return subprocess.run(["security", "list-keychains"], capture_output=True, timeout=10).returncode == 0
    except (OSError, subprocess.TimeoutExpired):
        return False


def kc_get(svc):
    try:
        r = subprocess.run(["security", "find-generic-password", "-a", kc_user(), "-s", svc, "-w"],
                           capture_output=True, text=True, timeout=10)
    except (OSError, subprocess.TimeoutExpired):
        return None
    v = r.stdout.rstrip("\n")
    return v if r.returncode == 0 and v else None


def kc_set(svc, value):
    try:
        r = subprocess.run(["security", "add-generic-password", "-U", "-a", kc_user(), "-s", svc, "-w", value],
                           capture_output=True, timeout=10)
    except (OSError, subprocess.TimeoutExpired):
        r = None
    if r is None or r.returncode != 0:
        die(f"no pude escribir en el llavero ({svc})")


def kc_slot(name):
    """La entrada del llavero donde vive el token de esa cuenta cuando no está en ~/.claude."""
    if name == "default":
        return DEFAULT_SLOT
    return f"{KC_SERVICE}-{hashlib.sha256(path(name).encode()).hexdigest()[:8]}"


def main_claude_json():
    return os.environ.get("BK_CLAUDE_JSON") or os.path.join(HOME, ".claude.json")


def acct_json(name):
    """El JSON donde vive el oauthAccount de esa cuenta cuando no está en ~/.claude."""
    return DEFAULT_JSON if name == "default" else os.path.join(path(name), ".claude.json")


def read_json(f):
    try:
        with open(f, encoding="utf-8") as fh:
            d = json.load(fh)
        return d if isinstance(d, dict) else {}
    except (OSError, ValueError):
        return {}


def write_json(f, d):
    """Como save_json, pero en cualquier carpeta y sin abrirle permisos (~/.claude.json, el de una cuenta: 0600)."""
    tmp = f"{f}.bk{os.getpid()}"
    fd = os.open(tmp, os.O_WRONLY | os.O_CREAT | os.O_TRUNC, 0o600)
    with os.fdopen(fd, "w", encoding="utf-8") as fh:
        json.dump(d, fh, indent=2, ensure_ascii=False)
    os.replace(tmp, f)


def json_email(d):
    a = d.get("oauthAccount")
    e = a.get("emailAddress") if isinstance(a, dict) else None
    return e.strip() if isinstance(e, str) and "@" in e else None


def live_of(prov):
    name = read_json(LIVE).get(prov, "")
    return name if isinstance(name, str) and name and (name == "default" or provider(name) == prov) else "default"


def set_live(prov, name):
    d = read_json(LIVE)
    if name == "default":
        d.pop(prov, None)
    else:
        d[prov] = name
    save_json(LIVE, d)


def swap_claude(new):
    """Pone la cuenta new en ~/.claude (llavero + oauthAccount de ~/.claude.json), guardando antes la que estaba."""
    cur = live_of("claude")
    if new == cur:
        return
    # Primero lo nuevo: sin sesión, falla sin tocar nada
    tok = kc_get(kc_slot(new))
    if not tok:
        die(f"la cuenta {new} no tiene sesión iniciada: bk account login {new}" + (" claude" if new == "default" else ""))
    new_acct = read_json(acct_json(new)).get("oauthAccount")
    main_json = main_claude_json()
    live = read_json(main_json)
    # Guardar la que sale, salvo que en ~/.claude haya otra (un /login a mano): no se pisa la guardada
    want, got = json_email(read_json(acct_json(cur))), json_email(live)
    if want and got and want != got:
        print(f"bk account: en ~/.claude había {got}, no {want} (la cuenta {cur}): no la guardo en {cur}", file=sys.stderr)
    else:
        old = kc_get(KC_SERVICE)
        if old:
            kc_set(kc_slot(cur), old)
        if isinstance(live.get("oauthAccount"), dict):
            saved = read_json(acct_json(cur))
            saved["oauthAccount"] = live["oauthAccount"]
            if cur == "default":
                os.makedirs(ROOT, exist_ok=True)
            write_json(acct_json(cur), saved)
    kc_set(KC_SERVICE, tok)
    if isinstance(new_acct, dict):
        live["oauthAccount"] = new_acct
    else:
        live.pop("oauthAccount", None)
    write_json(main_json, live)
    set_live("claude", new)


def live_reload():
    """Después de rehacer el login de la cuenta que está en ~/.claude (lo escribe en su carpeta): traerlo."""
    cur = live_of("claude")
    if cur == "default" or not kc_ok():
        return
    tok = kc_get(kc_slot(cur))
    if not tok:
        die(f"la cuenta {cur} no tiene sesión iniciada")
    kc_set(KC_SERVICE, tok)
    acct = read_json(acct_json(cur)).get("oauthAccount")
    if isinstance(acct, dict):
        live = read_json(main_claude_json())
        live["oauthAccount"] = acct
        write_json(main_claude_json(), live)


def main(argv):
    cmd = argv[0] if argv else "list"
    if cmd == "list":
        sp = argv[argv.index("--space") + 1] if "--space" in argv[:-1] else ""
        listing("--json" in argv, sp)
    elif cmd == "new" and len(argv) in (2, 3):
        new(argv[1], argv[2] if len(argv) == 3 else "")
    elif cmd == "provider" and len(argv) == 2:
        print(provider(argv[1]))
    elif cmd == "email" and len(argv) <= 2:
        e = email(argv[1] if len(argv) == 2 else "")
        if not e:
            sys.exit(1)
        print(e)
    elif cmd == "env" and len(argv) == 2:
        env(argv[1])
    elif cmd == "space" and len(argv) == 3:
        space(argv[1], argv[2])
    elif cmd == "space-use" and len(argv) in (3, 4) and (len(argv) == 3 or argv[3] in VAR):
        space_use(argv[1], argv[2], argv[3] if len(argv) == 4 else "")
    elif cmd == "global" and len(argv) == 2 and argv[1] in VAR:
        print(global_of(argv[1]))
    elif cmd == "live" and len(argv) == 2 and argv[1] in VAR:
        print(live_of(argv[1]))
    elif cmd == "live-reload" and len(argv) == 1:
        live_reload()
    elif cmd == "global-use" and len(argv) in (2, 3) and (len(argv) == 2 or argv[2] in VAR):
        global_use(argv[1], argv[2] if len(argv) == 3 else "")
    else:
        print(__doc__, file=sys.stderr)
        sys.exit(2)


if __name__ == "__main__":
    main(sys.argv[1:])
