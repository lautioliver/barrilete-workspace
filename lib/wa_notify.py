#!/usr/bin/env python3
"""Prototipo: avisa por WhatsApp (Kapso) cuando un agente espera permiso, termina o falla.

Solo lee el estado que escribe hooks/agent_state.sh (~/.cache/sketchybar/agents/*.json) y manda
un texto por la API de Kapso. No escribe nada ni le manda nada a los agentes.

Variables:
  KAPSO_API_KEY          clave del proyecto de Kapso
  KAPSO_PHONE_NUMBER_ID  id del número que manda (el del sandbox)
  WA_TO                  tu número, solo dígitos con código de país (5491122334455)
  WA_STATE_DIR           otra carpeta de estado (para pruebas)
  WA_DRY_RUN=1           imprime en vez de mandar
  WA_INTERVAL            segundos entre lecturas (3)

WhatsApp solo deja mandar texto libre dentro de las 24 h siguientes a tu último mensaje al número:
si deja de llegar, mandale cualquier cosa al número del sandbox.
"""
import glob
import json
import os
import sys
import time
import urllib.error
import urllib.request

STATE_DIR = os.environ.get("WA_STATE_DIR") or os.path.expanduser("~/.cache/sketchybar/agents")
INTERVAL = float(os.environ.get("WA_INTERVAL", "3"))
DRY = os.environ.get("WA_DRY_RUN") == "1"
NOTIFY = {"waiting": "⏸ espera permiso", "done": "✅ terminó", "error": "❌ falló"}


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


def label(sid, data):
    cwd = data.get("cwd") or ""
    name = os.path.basename(cwd.rstrip("/")) or sid[:8]
    bits = [name]
    for key in ("ref", "role"):
        if data.get(key) and data[key] not in ("-", "none"):
            bits.append(str(data[key]))
    if data.get("pane"):
        bits.append(f"[{data['pane']}]")
    return " ".join(bits)


def send(text):
    if DRY:
        print(f"[dry-run] {text}", flush=True)
        return True
    key = os.environ["KAPSO_API_KEY"]
    pnid = os.environ["KAPSO_PHONE_NUMBER_ID"]
    body = json.dumps({
        "messaging_product": "whatsapp",
        "to": os.environ["WA_TO"],
        "type": "text",
        "text": {"body": text},
    }).encode()
    req = urllib.request.Request(
        f"https://api.kapso.ai/meta/whatsapp/v24.0/{pnid}/messages",
        data=body, method="POST",
        headers={"X-API-Key": key, "Content-Type": "application/json"},
    )
    try:
        with urllib.request.urlopen(req, timeout=15) as resp:
            print(f"enviado ({resp.status}): {text}", flush=True)
            return True
    except urllib.error.HTTPError as e:
        print(f"error {e.code}: {e.read().decode(errors='replace')[:300]}", file=sys.stderr, flush=True)
    except (urllib.error.URLError, OSError) as e:
        print(f"error de red: {e}", file=sys.stderr, flush=True)
    return False


def main():
    if not DRY:
        missing = [v for v in ("KAPSO_API_KEY", "KAPSO_PHONE_NUMBER_ID", "WA_TO") if not os.environ.get(v)]
        if missing:
            sys.exit(f"faltan: {', '.join(missing)} (o WA_DRY_RUN=1)")
    if len(sys.argv) > 1 and sys.argv[1] == "--test":
        sys.exit(0 if send("👋 bk: prueba de aviso por WhatsApp") else 1)
    # Lo que ya estaba al arrancar no se avisa: solo los cambios.
    last = {sid: d.get("state") for sid, d in read_states().items()}
    print(f"mirando {STATE_DIR} ({len(last)} sesiones)", flush=True)
    while True:
        time.sleep(INTERVAL)
        now = read_states()
        for sid, data in now.items():
            state = data.get("state")
            if state != last.get(sid) and state in NOTIFY:
                send(f"{NOTIFY[state]}: {label(sid, data)}")
            last[sid] = state
        for sid in set(last) - set(now):
            del last[sid]


if __name__ == "__main__":
    try:
        main()
    except KeyboardInterrupt:
        pass
