#!/usr/bin/env python3
"""Avisos de los agentes por WhatsApp (Kapso): cuando uno espera permiso, termina o falla.

  wa_notify.py run      vigila el estado (lo lanza `bk wa on` en segundo plano)
  wa_notify.py test     manda un mensaje de prueba
  wa_notify.py check    dice si la configuración está completa (sin mostrar la clave)

Solo lee el estado que escribe hooks/agent_state.sh (~/.cache/sketchybar/agents/*.json): no escribe en él
ni le manda nada a los agentes. Los cambios que llegan seguidos van juntos en un mensaje.

Configuración:
  ~/.config/bk/whatsapp.json  {"phone_number_id": "...", "to": "549...", "batch_s": 20, "states": [...]}
  la clave de Kapso           en el llavero, servicio bk-kapso (`bk wa key`); o KAPSO_API_KEY
  KAPSO_PHONE_NUMBER_ID, WA_TO pisan al archivo. WA_DRY_RUN=1 imprime en vez de mandar.
  WA_STATE_DIR, WA_CONFIG     otras rutas (para pruebas). WA_INTERVAL: segundos entre lecturas (3).

WhatsApp solo deja mandar texto libre en las 24 h siguientes a tu último mensaje al número: si los avisos
dejan de llegar, escribile cualquier cosa al número.
"""
import glob
import json
import os
import shutil
import subprocess
import sys
import time
import urllib.error
import urllib.request

LIB = os.path.dirname(os.path.abspath(__file__))
STATE_DIR = os.environ.get("WA_STATE_DIR") or os.path.expanduser("~/.cache/sketchybar/agents")
CONFIG = os.environ.get("WA_CONFIG") or os.path.expanduser("~/.config/bk/whatsapp.json")
INTERVAL = float(os.environ.get("WA_INTERVAL", "3"))
DRY = os.environ.get("WA_DRY_RUN") == "1"
KEYCHAIN = "bk-kapso"
TEXT = {"waiting": "⏸ espera permiso", "done": "✅ terminó", "error": "❌ falló"}
API = "https://api.kapso.ai/meta/whatsapp/v24.0/{}/messages"


def log(msg):
    print(time.strftime("%H:%M:%S"), msg, flush=True)


def load_config():
    cfg = {}
    try:
        with open(CONFIG) as f:
            cfg = json.load(f) or {}
    except (OSError, ValueError):
        pass
    pnid = os.environ.get("KAPSO_PHONE_NUMBER_ID") or str(cfg.get("phone_number_id") or "")
    to = os.environ.get("WA_TO") or str(cfg.get("to") or "")
    states = [s for s in (cfg.get("states") or list(TEXT)) if s in TEXT]
    try:
        batch = max(0.0, float(cfg.get("batch_s", 20)))
    except (TypeError, ValueError):
        batch = 20.0
    return {"pnid": pnid, "to": "".join(c for c in to if c.isdigit()), "states": states, "batch": batch}


def api_key():
    k = os.environ.get("KAPSO_API_KEY")
    if k:
        return k
    if not shutil.which("security"):
        return ""
    try:
        r = subprocess.run(["security", "find-generic-password", "-s", KEYCHAIN, "-w"],
                           capture_output=True, text=True, timeout=5, stdin=subprocess.DEVNULL)
    except (OSError, subprocess.SubprocessError):
        return ""
    return r.stdout.strip() if r.returncode == 0 else ""


def missing(cfg):
    out = []
    if not cfg["pnid"]:
        out.append(f"phone_number_id ({CONFIG})")
    if not cfg["to"]:
        out.append(f"to ({CONFIG})")
    if not DRY and not api_key():
        out.append("la clave de Kapso (bk wa key)")
    return out


def send(cfg, text):
    if DRY:
        log(f"[dry-run] {text}")
        return True
    body = json.dumps({"messaging_product": "whatsapp", "to": cfg["to"], "type": "text",
                       "text": {"body": text}}).encode()
    req = urllib.request.Request(API.format(cfg["pnid"]), data=body, method="POST",
                                 headers={"X-API-Key": api_key(), "Content-Type": "application/json"})
    try:
        with urllib.request.urlopen(req, timeout=15) as resp:
            log(f"enviado ({resp.status}): {text!r}")
            return True
    except urllib.error.HTTPError as e:
        log(f"error {e.code}: {e.read().decode(errors='replace')[:300]}")
    except (urllib.error.URLError, OSError) as e:
        log(f"error de red: {e}")
    return False


def read_states():
    out = {}
    for path in glob.glob(os.path.join(STATE_DIR, "*.json")):
        try:
            with open(path) as f:
                data = json.load(f)
        except (OSError, ValueError):
            continue
        if isinstance(data, dict):
            out[os.path.basename(path)[:-5]] = data
    return out


def pane_names():
    """{pane: nombre de ventana o chat de bk}. Vacío si no se puede preguntar (sin Herdr ni tmux)."""
    if os.environ.get("WA_NO_NAMES") == "1":
        return {}
    try:
        sys.path.insert(0, LIB)
        import agents as A
        names = {pane: win for win, pane in A.windows().items()}
        for key, (pane, name, _wid) in A.chats({}).items():
            names.setdefault(pane, name or key)
        return names
    except Exception:   # nombres lindos o no, el aviso sale igual
        return {}


def title(sid):
    try:
        sys.path.insert(0, LIB)
        import agents as A
        return A.session_title(sid)
    except Exception:
        return ""


def project(cwd):
    parts = (cwd or "").rstrip("/").split("/")
    if len(parts) >= 2 and parts[-2].endswith("-wt"):
        return f"{parts[-2][:-3]}#{parts[-1]}"
    return parts[-1] if parts and parts[-1] else ""


def label(sid, data, names):
    name = names.get(data.get("pane") or "") or title(sid) or ""
    proj = project(data.get("cwd"))
    bits = [name or proj or sid[:8]]
    if name and proj and proj not in name:
        bits.append(f"({proj})")
    ref = data.get("ref")
    if ref and ref not in ("-", "none") and str(ref).lstrip("#") not in " ".join(bits):   # i111 ya dice #111
        bits.append(str(ref))
    return " ".join(bits)


def render(events, names):
    """events: [(sid, state, data)] -> el texto del mensaje. Una línea por agente, con su último estado."""
    last = {}
    for sid, state, data in events:
        last.pop(sid, None)
        last[sid] = (state, data)
    lines = [f"{TEXT[st]}: {label(sid, d, names)}" for sid, (st, d) in last.items()]
    return lines[0] if len(lines) == 1 else "bk:\n" + "\n".join(lines)


def run(cfg):
    prev = {sid: d.get("state") for sid, d in read_states().items()}   # lo de antes de arrancar no se avisa
    log(f"mirando {STATE_DIR} ({len(prev)} sesiones), avisa {', '.join(cfg['states'])}, junta {cfg['batch']:g}s")
    pending, first = [], 0.0
    while True:
        time.sleep(INTERVAL)
        now = read_states()
        for sid, data in now.items():
            st = data.get("state")
            if st != prev.get(sid) and st in cfg["states"]:
                if not pending:
                    first = time.time()
                pending.append((sid, st, data))
            prev[sid] = st
        for sid in set(prev) - set(now):
            del prev[sid]
        # Manda cuando pasó la ventana desde el primer cambio. Si falla, reintenta en la próxima vuelta.
        if pending and time.time() - first >= cfg["batch"]:
            if send(cfg, render(pending, pane_names())):
                pending = []
            elif time.time() - first > 600:
                log(f"descarto {len(pending)} avisos tras 10 min de fallas")
                pending = []


def main():
    cmd = sys.argv[1] if len(sys.argv) > 1 else "run"
    cfg = load_config()
    if cmd == "check":
        m = missing(cfg)
        print("falta: " + "; ".join(m) if m else f"listo: avisa a +{cfg['to']} desde {cfg['pnid']}")
        return 1 if m else 0
    if cmd not in ("run", "test"):
        print(__doc__, file=sys.stderr)
        return 2
    m = missing(cfg)
    if m:
        print("falta: " + "; ".join(m), file=sys.stderr)
        return 1
    if cmd == "test":
        return 0 if send(cfg, "👋 bk: prueba de aviso por WhatsApp") else 1
    try:
        run(cfg)
    except KeyboardInterrupt:
        pass
    return 0


if __name__ == "__main__":
    sys.exit(main())
