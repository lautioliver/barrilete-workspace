#!/usr/bin/env python3
"""Perfiles de Codex de bk (codex/bk-*.config.toml): qué perfil usa cada rol y su instalación en $CODEX_HOME.

  codex_profiles.py for-role <rol> [codex_home]   el perfil del rol si está instalado (nada si no)
  codex_profiles.py install <codex/ del repo> <codex_home>   copia los que faltan o cambiaron y registra el hook
                                                             de bk (hooks/codex_handoff.py) en hooks.json; dice qué hizo
  codex_profiles.py status <codex/ del repo> <codex_home>    instalado, desactualizado o falta, uno por renglón

Codex lee `-p <nombre>` como $CODEX_HOME/<nombre>.config.toml sobre config.toml. Las cuentas de bk account
comparten estos archivos con la principal por symlink (lib/accounts.py, SHARED).
"""
import filecmp, json, os, shlex, shutil, sys

# Los eventos de Codex en que corre hooks/codex_handoff.py (el mismo registro que .codex/hooks.json del repo):
# el estado de la sesión y, en Stop, el cierre del handoff.
HOOK_EVENTS = ["SessionStart", "UserPromptSubmit", "PreToolUse", "PostToolUse", "PermissionRequest",
               "Interrupt", "SessionEnd", "Stop"]
HOOK_MARK = "codex_handoff.py"

ROLES = {"planner": "bk-orquestador", "orchestrator": "bk-orquestador", "implementer": "bk-implementador",
         "implementer-light": "bk-liviano", "reviewer": "bk-liviano"}
NAMES = sorted(set(ROLES.values()))
FILES = [f"{n}.config.toml" for n in NAMES]


def home(arg=None):
    return arg or os.environ.get("CODEX_HOME") or os.path.join(os.path.expanduser("~"), ".codex")


def for_role(role, codex_home=None):
    name = ROLES.get(role)
    if name and os.path.isfile(os.path.join(home(codex_home), f"{name}.config.toml")):
        return name
    return ""


def state(src, dst):
    if not os.path.isfile(dst):
        return "falta"
    return "instalado" if filecmp.cmp(src, dst, shallow=False) else "desactualizado"


def hook_command(script):
    """El comando de un evento: si falta el script, no hace nada (como el registro de .codex/hooks.json)."""
    q = shlex.quote(script)
    return f'f={q}; [ -f "$f" ] || exit 0; exec python3 "$f"'


def _has_mark(entry):
    return isinstance(entry, dict) and any(
        isinstance(h, dict) and HOOK_MARK in str(h.get("command", "")) for h in entry.get("hooks") or [])


def install_hooks(src_dir, codex_home):
    """Registra hooks/codex_handoff.py en <codex_home>/hooks.json: agrega solo los eventos que no lo tienen y
    conserva todo lo demás. Si el archivo no es un JSON con la forma esperada, no lo toca. Devuelve True si
    quedó bien (o ya estaba)."""
    script = os.path.join(os.path.dirname(os.path.abspath(src_dir)), "hooks", "codex_handoff.py")
    # Una cuenta de bk comparte hooks.json con la principal por symlink: se escribe el archivo real
    dst = os.path.realpath(os.path.join(codex_home, "hooks.json"))
    data = {}
    if os.path.exists(dst) and os.path.getsize(dst) > 0:
        try:
            with open(dst, encoding="utf-8") as f:
                data = json.load(f)
        except (OSError, ValueError):
            print("hooks.json: no es un JSON válido; no lo toco (revisalo a mano)", file=sys.stderr)
            return False
    hooks = data.get("hooks", {}) if isinstance(data, dict) else None
    if not isinstance(hooks, dict):
        print("hooks.json: la clave «hooks» no tiene la forma esperada; no lo toco", file=sys.stderr)
        return False
    if any(not isinstance(hooks.get(ev, []), list) for ev in HOOK_EVENTS):
        print("hooks.json: un evento no tiene la forma esperada; no lo toco", file=sys.stderr)
        return False
    cmd = hook_command(script)
    added = []
    for ev in HOOK_EVENTS:
        groups = hooks.setdefault(ev, [])
        if any(_has_mark(g) for g in groups):
            continue
        groups.append({"hooks": [{"type": "command", "command": cmd}]})
        added.append(ev)
    if not added:
        print("hooks.json: el hook de bk ya estaba")
        return True
    data["hooks"] = hooks
    os.makedirs(os.path.dirname(dst), exist_ok=True)
    with open(dst + ".tmp", "w", encoding="utf-8") as f:
        json.dump(data, f, ensure_ascii=False, indent=2)
        f.write("\n")
    os.replace(dst + ".tmp", dst)
    print(f"hooks.json: hook de bk registrado en {len(added)} eventos ({', '.join(added)})")
    return True


def install(src_dir, codex_home):
    os.makedirs(codex_home, exist_ok=True)
    for fn in FILES:
        src, dst = os.path.join(src_dir, fn), os.path.join(codex_home, fn)
        st = state(src, dst)
        if st == "instalado":
            print(f"{fn}: ya estaba")
            continue
        shutil.copyfile(src, dst + ".tmp")
        os.replace(dst + ".tmp", dst)
        print(f"{fn}: {'actualizado' if st == 'desactualizado' else 'instalado'}")
    return install_hooks(src_dir, codex_home)


def main(argv):
    if len(argv) >= 2 and argv[0] == "for-role":
        print(for_role(argv[1], argv[2] if len(argv) > 2 else None))
    elif len(argv) == 3 and argv[0] == "install":
        return 0 if install(argv[1], argv[2]) else 1
    elif len(argv) == 3 and argv[0] == "status":
        for fn in FILES:
            print(f"{fn}: {state(os.path.join(argv[1], fn), os.path.join(argv[2], fn))}")
    else:
        print(__doc__.strip(), file=sys.stderr)
        return 2
    return 0


if __name__ == "__main__":
    sys.exit(main(sys.argv[1:]))
