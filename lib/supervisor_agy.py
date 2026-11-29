"""Adaptador de Agy para el supervisor (#38, ADR-003 "Acreditación por harness" y "Enlace del lease").

Candidato de lectura y estado: contrasta las marcas de sesión que dejaría el hook `SessionStart` de Agy con el
proceso vivo (PID y hora de inicio). Ante cualquier duda, "unknown" o None: eso nunca libera ni enlaza un lease.

Lo propio de Agy (evidencia de agy 1.5.18 en ADR-003):
- Un subagente arranca con su propio `SessionStart`, otro `conversationId`, el mismo PID y hora de inicio, y hereda
  `BK_RUN_ID` y `BK_LEASE_ID`: tener el lease no alcanza para atribuir una marca a la sesión principal. Sin
  señal (`is_main` por defecto) no se enlaza ninguna marca y toda sesión es "unknown": el lease sigue `reserved`
  con issue y slot. La señal candidata es `launched_main`: el `conversation_id` que informa el proceso que lanzó
  bk (`init_conversation` en stream-json, temprano; `conversation_of` en la salida JSON, al final), cruzado con
  el PID de ese proceso (agy 1.5.19, tres corridas headless; ver tests/fixtures/agy/). No cubre el modo
  interactivo.
- No hay evento de fin de sesión (`Stop` es por turno): solo la ausencia del proceso `agy` prueba el fin, y una
  marca con `ended_at` no es de este harness.
- El modelo es el `modelName` que trae cada hook, tal cual, o "unknown". Puede cambiar dentro de una sesión, así
  que se atribuye por evento, no por sesión.

La lectura de las marcas (ruta, JSON, escritura atómica) es genérica y la trae #39: acá llega por `read_mark` y
`list_sessions`. Este módulo no se registra en `supervisor.HARNESS_ADAPTERS` ni agrega "agy" a `HARNESSES`.
"""
import json
import os
import re
import subprocess

import supervisor

HARNESS = "agy"
MARK_SCHEMA = 1
MARK_KEYS = {"schema", "harness", "session_id", "pid", "process_start", "started_at", "ended_at",
             "run_id", "lease_id"}
PS_ENV = {"PATH": "/bin:/usr/bin", "LC_ALL": "C", "TZ": "UTC"}  # el mismo que supervisor.process_start_time
MAX_INIT_BYTES = 4096
MODEL = re.compile(r"[A-Za-z0-9][A-Za-z0-9._:/@-]{0,127}")


def unverified_main(mark):
    """Sin señal verificada de que una marca es de la sesión principal (ADR-003, pregunta abierta de Agy)."""
    return False


def is_agy(command):
    return any(os.path.basename(w) == "agy" for w in command.split()[:2])


def process_info(pid):
    """(hora de inicio, comando) del PID, o None si no existe. OSError si ps no puede verificarlo.

    Lee la hora, el comando y otra vez la hora: el comando vale solo si el PID siguió siendo el mismo proceso.
    Si en el medio desapareció o se reusó, eso se verificó: None (el proceso de la marca ya no está). Si ps
    falló con el mismo proceso vivo, es una falla de medición: OSError, nunca absent. Un comando vacío no es
    agy, así que da unknown más arriba."""
    start = supervisor.process_start_time(pid)
    if start is None:
        return None
    result = subprocess.run(["ps", "-p", str(pid), "-o", "command="], capture_output=True, text=True,
                            timeout=5, env=PS_ENV)
    if supervisor.process_start_time(pid) != start:
        return None
    if result.returncode != 0:
        raise OSError("ps no pudo leer el comando de un proceso vivo")
    return start, result.stdout.strip()


def _instant(value):
    try:
        supervisor.timestamp(value, "timestamp")
        return supervisor.parse_time(value)
    except (ValueError, TypeError):
        return None


def _uuid_or_none(value):
    if value is None:
        return True
    try:
        supervisor.identifier(value, "id")
    except ValueError:
        return False
    return True


def valid_mark(mark, session_id):
    """True si es la marca de Agy de esa sesión, sin `ended_at` y con todos sus campos válidos."""
    if not isinstance(mark, dict) or set(mark) != MARK_KEYS:
        return False
    pid = mark["pid"]
    return (type(mark["schema"]) is int and mark["schema"] == MARK_SCHEMA
            and mark["harness"] == HARNESS and mark["session_id"] == session_id
            and isinstance(session_id, str) and supervisor.SESSION_ID.fullmatch(session_id) is not None
            and type(pid) is int and pid > 1
            and isinstance(mark["process_start"], str) and 0 < len(mark["process_start"]) <= 64
            and _instant(mark["started_at"]) is not None
            and mark["ended_at"] is None
            and _uuid_or_none(mark["run_id"]) and _uuid_or_none(mark["lease_id"]))


def conversation_of(output):
    """El `conversation_id` de la salida del proceso que lanzó bk, o None si falta. Una marca solo existe con un
    id válido (valid_mark), así que uno inválido no enlaza nada.

    Es para el resultado de `--output-format json` (verificado con agy 1.5.19: llega al final, coincide con el
    `SessionStart` del padre y no con el del hijo). En stream-json, la identidad temprana sale solo de
    `init_conversation`. No cubre el modo interactivo."""
    cid = output.get("conversation_id") if isinstance(output, dict) else None
    return cid if isinstance(cid, str) else None


def init_conversation(stream):
    """El `conversation_id` del evento `init` de `--output-format stream-json`, o None.

    `stream` son las líneas del stdout que abrió el lanzador para el proceso agy que lanzó (no un archivo ni otra
    fuente). Solo vale si la primera línea es ese `init` (`{"event": "init", "conversation_id": …}`): lee esa
    sola línea y deja el resto al lanzador. Verificado con agy 1.5.19 en headless (2026-11-29, tercera corrida):
    el `init` llegó 64,4 ms antes del `SessionStart` del padre y unos 6 s antes del del hijo, y su id coincidió
    con el del padre y el del resultado, no con el del hijo. Cualquier otra cosa da None y el lease sigue
    `reserved`. No cubre el modo interactivo."""
    for line in stream:
        if len(line) > MAX_INIT_BYTES:
            return None
        try:
            event = json.loads(line)
        except ValueError:
            return None
        if not isinstance(event, dict) or event.get("event") != "init":
            return None
        cid = event.get("conversation_id")
        return cid if isinstance(cid, str) and supervisor.SESSION_ID.fullmatch(cid) else None
    return None


def launched_main(pid, conversation_id):
    """`is_main` para AgyAdapter: la marca es de la conversación que informó el proceso que lanzó bk, y de su PID.
    Un `SessionStart` suelto no identifica a la principal: la señal sale del lanzamiento, no de la marca."""
    def is_main(mark):
        return mark["session_id"] == conversation_id and mark["pid"] == pid
    return is_main


class AgyAdapter:
    def __init__(self, read_mark, list_sessions, process_info=process_info, is_main=unverified_main):
        self.read_mark = read_mark
        self.list_sessions = list_sessions
        self.process_info = process_info
        self.is_main = is_main

    def _main_mark(self, session_id):
        mark = self.read_mark(session_id)
        if not valid_mark(mark, session_id) or self.is_main(mark) is not True:
            return None
        return mark

    def _process(self, mark):
        """alive: el proceso agy de la marca; absent: no está o el PID es de otro; unknown: otro programa.
        Si ps falla, la excepción sube y el llamador responde unknown o None."""
        proc = self.process_info(mark["pid"])
        if proc is None or proc[0] != mark["process_start"]:
            return "absent"
        return "alive" if is_agy(proc[1]) else "unknown"

    def session_state(self, session_id):
        """alive: la marca principal y su proceso agy vivos. absent: el proceso ya no está o su PID se reusó
        (Agy no tiene evento de fin). unknown: lo demás, también la sesión de un hijo o sin señal de principal."""
        try:
            mark = self._main_mark(session_id)
            return "unknown" if mark is None else self._process(mark)
        except Exception:  # una falla del adaptador nunca prueba nada
            return "unknown"

    def link_mark(self, run_id, lease_id):
        """[pid, process_start, session_id] de la marca principal a enlazar a un lease `reserved`, o None.

        Candidatas: marcas principales (con señal verificada) con este run_id y lease_id y su proceso agy vivo.
        Marcas de más de un proceso, o un empate en la más vieja, son ambiguas: None, y el lease sigue reserved."""
        try:
            candidates = []
            for session_id in self.list_sessions():
                mark = self._main_mark(session_id)
                if mark is None or (mark["run_id"], mark["lease_id"]) != (run_id, lease_id):
                    continue
                if self._process(mark) == "alive":
                    candidates.append(mark)
            if not candidates or len({(m["pid"], m["process_start"]) for m in candidates}) > 1:
                return None
            candidates.sort(key=lambda m: _instant(m["started_at"]))
            if len(candidates) > 1 and _instant(candidates[0]["started_at"]) == _instant(candidates[1]["started_at"]):
                return None
            first = candidates[0]
            return [first["pid"], first["process_start"], first["session_id"]]
        except Exception:  # una falla nunca enlaza
            return None

    def attribution(self, model_name):
        """Harness y modelo exacto de un evento: el `modelName` del hook tal cual, o "unknown". Nunca el del plan."""
        exact = isinstance(model_name, str) and MODEL.fullmatch(model_name) is not None
        return {"harness": HARNESS, "model": model_name if exact else "unknown"}
