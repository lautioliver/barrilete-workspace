#!/usr/bin/env python3
"""bk sueltos (#72): lo descartable de los agentes en un solo lugar, y un aviso de lo que quedó fuera de lugar.

Un agente que lanza bk arranca con TMPDIR en una subcarpeta propia de su sesión, dentro de la carpeta de
descartables (por defecto ~/.cache/bk/tmp; BK_TMP_ROOT la cambia). Lo que crea con mktemp "${TMPDIR:-/tmp}/…" cae
ahí y no en /tmp. Los worktrees se quedan en <repo>-wt (el nombre del proyecto sale de esa convención).

  sueltos.py session <ventana>          crea la subcarpeta de una sesión y imprime su ruta (la usa bk al lanzar)
  sueltos.py [--dias N] [--codex]       el aviso: lista y no toca nada

El aviso lista, del proyecto donde corrés (el repo y su <repo>-wt):
  - lo que hay en <repo>-wt y no es un worktree registrado (ni una carpeta que solo contiene worktrees, como feat/),
  - los worktrees de revisión que quedaron al lado del repo (<repo>-revision-<pr>-<sufijo>),
  - los registros de worktree cuya carpeta ya no existe,
  - las sesiones de la carpeta de descartables, con las de más de N días (7) marcadas como viejas,
  - con --codex, lo que dejó Codex en ~/Documents/Codex (BK_CODEX_DIR). Lo escribe Codex y no bk: por eso es opcional.
Nunca borra ni mueve nada: borrar es decisión de la persona.

El tamaño es el aparente (du): los clones de node_modules (pnpm) comparten bloques y cuentan de más. Con los
worktrees de un proyecto, du sumó 27 GB y al borrarlos se liberó cerca de 1 GB.
"""
import os
import re
import subprocess
import sys
import tempfile
import time

DEFAULT_DAYS = 7
SOCK_MAX = 104    # bytes de ruta de un socket de Unix en macOS (Linux: 108)
SOCK_ROOM = 30    # lugar para el nombre del socket dentro del TMPDIR ("claude-mcp-12345.sock" y parecidos)
NAME_MAX = 12     # de la ventana, en el nombre de la subcarpeta
DU_TIMEOUT = 10   # un du de un árbol enorme no cuelga el aviso


def tmp_root():
    return os.environ.get("BK_TMP_ROOT") or os.path.expanduser("~/.cache/bk/tmp")


def session(win):
    """Crea y devuelve la subcarpeta de una sesión. Sale con 3, sin crear nada, si la ruta no deja lugar a un socket."""
    root = tmp_root()
    name = re.sub(r"[^A-Za-z0-9._-]+", "-", win).strip("-.")[:NAME_MAX] or "s"
    # mkdtemp agrega 8 caracteres al prefijo: el largo final es este
    final = len(os.path.join(root, name + "-").encode()) + 8
    if final + SOCK_ROOM > SOCK_MAX:
        print(f"bk: la carpeta de descartables ({root}) deja una ruta de {final} bytes: un socket de Unix "
              f"({SOCK_MAX} como máximo) no entraría dentro. El agente usa el TMPDIR del sistema; "
              f"BK_TMP_ROOT puede apuntar a una ruta más corta.", file=sys.stderr)
        return 3
    os.makedirs(root, mode=0o700, exist_ok=True)
    print(tempfile.mkdtemp(prefix=name + "-", dir=root))
    return 0


def git(args, cwd):
    r = subprocess.run(["git", *args], cwd=cwd, capture_output=True, text=True)
    return r.stdout if r.returncode == 0 else ""


def worktrees(cwd):
    """[(ruta, existe)] de los worktrees registrados; el primero es el repo principal."""
    rows = []
    for ln in git(["worktree", "list", "--porcelain"], cwd).splitlines():
        if ln.startswith("worktree "):
            p = ln[len("worktree "):]
            rows.append((os.path.realpath(p), os.path.exists(p)))
    return rows


def newest(path):
    """mtime más reciente del elemento y de lo que tiene a primer nivel."""
    try:
        m = os.lstat(path).st_mtime
        if os.path.isdir(path) and not os.path.islink(path):
            with os.scandir(path) as it:
                for e in it:
                    m = max(m, e.stat(follow_symlinks=False).st_mtime)
        return m
    except OSError:
        return 0


def age(mtime, now):
    if not mtime:
        return "?"
    s = max(0, now - mtime)
    return f"hace {int(s // 86400)} d" if s >= 86400 else f"hace {int(s // 3600)} h" if s >= 3600 else "hace <1 h"


def size(path):
    """Tamaño aparente legible (du -sk), o ? si tarda demasiado."""
    try:
        r = subprocess.run(["du", "-sk", path], capture_output=True, text=True, timeout=DU_TIMEOUT)
        kb = int(r.stdout.split()[0])
    except (subprocess.TimeoutExpired, OSError, ValueError, IndexError):
        return "?"
    for unit, div in (("GB", 1 << 20), ("MB", 1 << 10)):
        if kb >= div:
            return f"{kb / div:.1f} {unit}"
    return f"{kb} KB"


def kind(path):
    return "enlace" if os.path.islink(path) else "carpeta" if os.path.isdir(path) else "archivo"


def entries(path):
    try:
        return sorted(e for e in os.listdir(path) if e != ".DS_Store")
    except OSError:
        return []


def safe(text):
    """El texto sin caracteres de control: un nombre de archivo con \n o \033 no rompe ni inyecta nada en la terminal."""
    return "".join(c if c.isprintable() else f"\\x{ord(c):02x}" if ord(c) < 256 else f"\\u{ord(c):04x}"
                   for c in str(text))


def row(path, now, shown=None, label=None):
    sz = size(path) if os.path.isdir(path) and not os.path.islink(path) else ""
    return f"  {label or kind(path):<8} {safe(shown or os.path.basename(path))}   {age(newest(path), now)}" \
           + (f" · {sz}" if sz else "")


def report(days, codex):
    now = time.time()
    wts = worktrees(os.getcwd())
    found = 0
    print("Sueltos de bk")
    if wts:
        main = wts[0][0]
        registered = {p for p, _ in wts}
        wt_dir = main + "-wt"
        loose = []
        for name in entries(wt_dir):
            full = os.path.join(wt_dir, name)
            p = full if os.path.islink(full) else os.path.realpath(full)
            # un worktree registrado, o una carpeta que solo lleva worktrees adentro (feat/, fix/)
            if p in registered or any(r.startswith(p + os.sep) for r in registered):
                continue
            loose.append(full)
        if loose:
            found += len(loose)
            print(f"\nDentro de {safe(wt_dir)}, y no son worktrees registrados:")
            for p in loose:
                print(row(p, now))
        parent = os.path.dirname(main)
        revisions = [e for e in entries(parent) if e.startswith(os.path.basename(main) + "-revision-")]
        if revisions:
            found += len(revisions)
            print("\nWorktrees de revisión al lado del repo (borrarlos es decisión tuya):")
            for e in revisions:
                p = os.path.join(parent, e)
                reg = "registrado" if os.path.realpath(p) in registered else "sin registrar"
                print(row(p, now, f"{e}  ({reg})", "carpeta"))
        missing = [p for p, ok in wts[1:] if not ok]
        if missing:
            found += len(missing)
            print("\nRegistros de worktree cuya carpeta ya no existe (git worktree prune los quita):")
            for p in missing:
                print(f"  registro {safe(p)}")
    else:
        print("\nNo estás en un repo git: miro solo la carpeta de descartables.")

    root = tmp_root()
    sessions = [e for e in entries(root) if os.path.isdir(os.path.join(root, e))]
    if sessions:
        print(f"\nDescartables de los agentes en {safe(root)}:")
        for e in sessions:
            p = os.path.join(root, e)
            mt = newest(p)
            old = bool(mt) and now - mt > days * 86400
            found += old
            print(row(p, now, e, "sesión") + ("   (vieja)" if old else ""))
        print(f"  vieja = sin cambios hace más de {days} días (--dias N lo cambia)")

    if codex:
        cdir = os.environ.get("BK_CODEX_DIR") or os.path.expanduser("~/Documents/Codex")
        print(f"\nLo que dejó Codex en {safe(cdir)} (lo escribe Codex, no bk):")
        items = entries(cdir)
        for e in items or []:
            print(row(os.path.join(cdir, e), now, e))
        if not items:
            print("  nada")

    if not found:
        print("\nNada fuera de lugar.")
    print("\nEl tamaño es el aparente: los clones de node_modules (pnpm) comparten bloques, así que al borrar se "
          "libera menos de lo que suma.")
    print("No se borró ni movió nada: bk no limpia esto solo.")
    return 0


def main(argv):
    if argv and argv[0] == "session":
        if len(argv) != 2:
            print("uso: sueltos.py session <ventana>", file=sys.stderr)
            return 2
        return session(argv[1])
    days, codex, i = DEFAULT_DAYS, False, 0
    while i < len(argv):
        a = argv[i]
        if a == "--codex":
            codex = True
        elif a == "--dias" and i + 1 < len(argv) and argv[i + 1].isdigit():
            days = int(argv[i + 1])
            i += 1
        elif a in ("-h", "--help"):
            print("bk sueltos [--dias N] [--codex]: avisa de lo que quedó fuera de lugar; no borra ni mueve nada")
            return 0
        else:
            print("uso: bk sueltos [--dias N] [--codex]", file=sys.stderr)
            return 2
        i += 1
    return report(days, codex)


if __name__ == "__main__":
    sys.exit(main(sys.argv[1:]))
