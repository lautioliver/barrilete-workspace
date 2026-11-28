#!/usr/bin/env python3
"""La lista de espacios entre máquinas y las imágenes de la barra de Herdr (herdr/mods/agentes).

  espacios.py logo <archivo | file://…>
  espacios.py hosts

`logo`: Herdr solo muestra imágenes de su carpeta (~/.config/herdr-app, o HERDR_APP_HOME): copia el archivo a
mods/bk-agentes/logos/<sha256 corto>.<ext> e imprime esa ruta relativa, la que entiende image(). La misma imagen
dos veces da la misma ruta y una sola copia. Acepta png, jpg, webp y svg de hasta 1 MB; lo demás lo rechaza con una
línea en stderr (la barra la muestra) y sale con 1.

`hosts`: imprime JSON {"host": "<hostname propio>", "hosts": {"<alias>": "<host>", …}} con el hostname de esta
máquina (ADR-001 D4) y el `host` de cada máquina conectada en `hc machine ls` (ADR-001 D5). BK_HOSTNAME y BK_HC
permiten aislarlo en las pruebas.
"""
import hashlib, json, os, shutil, socket, subprocess, sys
from urllib.parse import unquote, urlparse

MAX = 1024 * 1024
EXT = {"png": "png", "jpg": "jpg", "jpeg": "jpg", "webp": "webp", "svg": "svg"}
DIR = os.path.join("mods", "bk-agentes", "logos")


def looks_like(ext, data):
    """El contenido es de ese tipo (no solo el nombre)."""
    if ext == "png":
        return data.startswith(b"\x89PNG\r\n\x1a\n")
    if ext == "jpg":
        return data.startswith(b"\xff\xd8")
    if ext == "webp":
        return data[:4] == b"RIFF" and data[8:12] == b"WEBP"
    return b"<svg" in data[:4096].lower()


def logo(src):
    if src.startswith("file://"):
        src = unquote(urlparse(src).path)
    src = os.path.expanduser(src.strip())
    name = os.path.basename(src)
    if not os.path.isfile(src):
        raise ValueError(f"no encuentro {name}")
    ext = EXT.get(name.rsplit(".", 1)[-1].lower() if "." in name else "")
    if not ext:
        raise ValueError(f"no es una imagen (png, jpg, webp o svg): {name}")
    if os.path.getsize(src) > MAX:
        raise ValueError(f"la imagen pesa más de 1 MB: {name}")
    with open(src, "rb") as f:
        data = f.read()
    if not looks_like(ext, data):
        raise ValueError(f"no es una imagen (png, jpg, webp o svg): {name}")
    home = os.environ.get("HERDR_APP_HOME") or os.path.expanduser("~/.config/herdr-app")
    rel = os.path.join(DIR, f"{hashlib.sha256(data).hexdigest()[:16]}.{ext}")
    dst = os.path.join(home, rel)
    if not os.path.isfile(dst):
        os.makedirs(os.path.dirname(dst), exist_ok=True)
        with open(dst + ".tmp", "wb") as f:
            f.write(data)
        os.replace(dst + ".tmp", dst)
    return rel


def hostname():
    h = (os.environ.get("BK_HOSTNAME") or socket.gethostname()).strip()
    if not h:
        raise ValueError("sin hostname")
    return h


def remote_hosts():
    hc = os.environ.get("BK_HC") or shutil.which("hc") or os.path.expanduser("~/.local/bin/hc")
    try:
        r = subprocess.run([hc, "machine", "ls", "--json"], capture_output=True, text=True, timeout=5)
        data = json.loads(r.stdout or "{}") if r.returncode == 0 else {}
    except (OSError, ValueError, TypeError, subprocess.TimeoutExpired):
        data = {}
    ms = data.get("machines") if isinstance(data, dict) else []
    if not isinstance(ms, list):
        ms = []
    return {
        m["name"]: m["host"]
        for m in ms
        if isinstance(m, dict)
        and m.get("state") == "connected"
        and isinstance(m.get("name"), str) and m["name"]
        and isinstance(m.get("host"), str) and m["host"]
    }


def hosts_info():
    return {"host": hostname(), "hosts": remote_hosts()}


def main():
    if len(sys.argv) == 2 and sys.argv[1] == "hosts":
        try:
            print(json.dumps(hosts_info(), ensure_ascii=False))
            return 0
        except (ValueError, OSError) as e:
            print(f"no pude leer las máquinas: {e}", file=sys.stderr)
            return 1
    if len(sys.argv) != 3 or sys.argv[1] != "logo":
        print("uso: espacios.py logo <archivo> | hosts", file=sys.stderr); return 2
    try:
        print(logo(sys.argv[2]))
    except (ValueError, OSError) as e:
        print(e if isinstance(e, ValueError) else f"no pude copiar la imagen: {e.strerror or e}", file=sys.stderr); return 1
    return 0


if __name__ == "__main__":
    sys.exit(main())
