"""Lanzamiento supervisado (#42, ADR-003): lanza el proceso de una asignación aprobada con lease reservado y
enlaza ese lease con el proceso y su sesión, con start_lease, heartbeat_lease y finish_lease de supervisor.py.

Orden (cada paso que falla deja el lease `reserved`; nada se cancela ni se libera solo):
1. Barrera: LAUNCH_ENABLED está en False y no hay variable ni flag que la abra. Se abre en el código cuando
   #37, #41 y los adaptadores estén aceptados. Mientras tanto `bk run --supervised` no lanza nada.
2. La asignación del plan aprobado tiene que coincidir con lo que se pide lanzar: issue, rol y worktree. El
   modelo y el proveedor salen del plan; no se rerutea por rol.
3. Hace falta un adaptador registrado para el harness (HARNESS_ADAPTERS) y evidencia de lanzamiento: hoy solo
   Agy en headless con stream-json (ADR-003; #38). Sin eso no se reclama ni se lanza.
4. Reclamo antes de crear el proceso: bajo el flock de supervisor.py se escribe `launch` en el lease. Un segundo
   lanzador ve el reclamo y no lanza, aunque el primero todavía no haya leído el init. El reclamo vive en
   state.json (lo ven todos los procesos y sobrevive reinicios). Un reclamo sin `started` (el lanzador se cayó,
   faltó el init o la marca) deja el lease `reserved` y reclamado: lo resuelve una persona.
5. Lanza el proceso con BK_RUN_ID y BK_LEASE_ID, lee solo el init del stdout que abrió (init_conversation) y
   guarda en el reclamo el PID, la hora de inicio y el conversation_id. Si falta el init o la marca principal,
   termina el proceso que lanzó (no tiene lease) y el lease queda `reserved`.
6. El adaptador de Agy reconoce la marca principal por ese reclamo (conversation_id, PID y hora iguales), así
   que el vínculo está en state.json y no en memoria del lanzador. Con la marca enlazada, start_lease.
7. Mientras el proceso vive, heartbeat_lease cada HEARTBEAT_SECONDS; cuando sale, finish_lease, que exige la
   salida verificada del proceso y de la sesión. Si no se puede verificar, el lease queda como esté y
   reconcile lo marca stale.

No cubre el modo interactivo (ADR-003: sin evidencia). La lectura de marcas de Agy repite la forma de la de
Claude Code de #39 (PR #60, sin integrar); se unifican cuando entre.
"""
import json
import os
import subprocess
import sys
import threading
import time

import supervisor as sv
import supervisor_agy as agy

LAUNCH_ENABLED = False  # #37, #41 y adaptadores pendientes (ADR-003, Barandas). Sin variable que lo abra.
LAUNCH_HARNESSES = {"agy"}  # harness con evidencia de lanzamiento (init temprano en stream-json)
INIT_TIMEOUT = 30
MARK_TIMEOUT = 10
MAX_MARK_BYTES = 4096
# acepte el model_id del plan y que el hook reporte exactamente ese modelo (modelName).


# --- El reclamo en el lease (state.json) ---------------------------------------------------------------------

def check_assignment(assignment, issue, role, worktree):
    if assignment["resource_kind"] != "issue" or assignment["resource_number"] != issue:
        sv.fail(f"la asignación aprobada es de otro recurso, no del issue #{issue}")
    if role is not None and assignment["role"] != role:
        sv.fail(f"la asignación aprobada es para el rol {assignment['role']}, no {role}")
    if os.path.realpath(worktree) != os.path.realpath(assignment["worktree"]):
        sv.fail("el worktree no es el de la asignación aprobada")


def claim(run_id, lease_id, issue, role, worktree):
    """Reclama el lanzamiento bajo el flock. Devuelve la asignación; falla sin escribir si no corresponde."""
    sv.identifier(run_id, "run_id")
    sv.identifier(lease_id, "lease_id")
    with sv.locked(write=True):
        state = sv.read_state()
        record, assignment, lease = sv.find_lease(state, run_id, lease_id)
        if record["status"] != "reserved" or record["approved_at"] is None:
            sv.fail(f"el plan no está reservado ({record['status']})")
        check_assignment(assignment, issue, role, worktree)
        if assignment["harness"] not in LAUNCH_HARNESSES or assignment["provider"] != "agy":
            sv.fail(f"sin evidencia de lanzamiento para el harness {assignment['harness']}; no se lanza")
        sv.require_adapter(assignment)
        if lease["status"] != "reserved":
            sv.fail(f"el lease no está reservado ({lease['status']})")
        if lease.get("launch") is not None:
            sv.fail("el lanzamiento de este lease ya está reclamado; no se lanza otro proceso")
        me = os.getpid()
        lease["launch"] = {"claimed_at": sv.iso(), "launcher_pid": me, "launcher_start": sv.process_start_time(me),
                           "pid": None, "process_start": None, "conversation_id": None, "outcome": "claimed"}
        sv.write_state(state)
    return assignment


def update_claim(run_id, lease_id, **fields):
    with sv.locked(write=True):
        state = sv.read_state()
        _, _, lease = sv.find_lease(state, run_id, lease_id)
        lease["launch"].update(fields)
        sv.write_state(state)


# --- Adaptador de Agy enlazado por el reclamo -----------------------------------------------------------------

def read_agy_mark(session_id):
    if not isinstance(session_id, str) or not sv.SESSION_ID.fullmatch(session_id):
        return None
    path = os.path.join(sv.STORE_DIR, "sessions", f"agy-{session_id}.json")
    try:
        fd = os.open(path, os.O_RDONLY | getattr(os, "O_NOFOLLOW", 0) | getattr(os, "O_NONBLOCK", 0))
    except OSError:
        return None
    try:
        raw = os.read(fd, MAX_MARK_BYTES + 1)
    except OSError:
        return None
    finally:
        os.close(fd)
    if len(raw) > MAX_MARK_BYTES:
        return None
    try:
        return json.loads(raw)
    except (ValueError, UnicodeDecodeError):
        return None


def list_agy_sessions():
    try:
        names = os.listdir(os.path.join(sv.STORE_DIR, "sessions"))
    except OSError:
        return []
    return [n[len("agy-"):-len(".json")] for n in names if n.startswith("agy-") and n.endswith(".json")]


def claimed_main(mark):
    """La marca es de la sesión principal si un reclamo de lanzamiento de su lease tiene su conversation_id, su
    PID y su hora de inicio: los que el lanzador leyó del proceso que abrió y del init de su stdout."""
    try:
        state = sv.read_state()
    except (ValueError, OSError):
        return False
    for record in state["plans"]:
        if record["plan"]["run_id"] != mark["run_id"]:
            continue
        launch = (record.get("leases") or {}).get(mark["lease_id"], {}).get("launch")
        if launch and launch["outcome"] in ("claimed", "started", "heartbeat_failed") and (
                launch["conversation_id"], launch["pid"], launch["process_start"]) == (
                mark["session_id"], mark["pid"], mark["process_start"]):
            return True
    return False


def agy_adapter():
    """El adaptador de Agy para HARNESS_ADAPTERS. No se registra acá: lo registra quien abra la barrera."""
    return agy.AgyAdapter(read_mark=read_agy_mark, list_sessions=list_agy_sessions, is_main=claimed_main)


# --- El lanzamiento -------------------------------------------------------------------------------------------

def agy_argv(assignment, prompt):
    return ["agy", "--model", assignment["model_id"], "--sandbox", "--output-format", "stream-json", "-p", prompt]

def spawn(assignment, env, prompt):
    return subprocess.Popen(agy_argv(assignment, prompt), cwd=assignment["worktree"], env=env,
                            stdin=subprocess.DEVNULL, stdout=subprocess.PIPE, stderr=subprocess.DEVNULL, text=True)


def read_init(stdout, timeout):
    result = {}
    def reader():
        result["cid"] = agy.init_conversation(stdout)
    thread = threading.Thread(target=reader, daemon=True)
    thread.start()
    thread.join(timeout)
    return result.get("cid")


def drain(stdout):
    """Lee y descarta el resto del stdout para que el proceso no se trabe con el pipe lleno."""
    def reader():
        for _ in stdout:
            pass
    threading.Thread(target=reader, daemon=True).start()


def stop(proc):
    proc.terminate()
    try:
        proc.wait(5)
    except subprocess.TimeoutExpired:
        proc.kill()
        proc.wait()


def wait_mark(adapter, run_id, lease_id, expected, timeout, sleep):
    deadline = time.monotonic() + timeout
    while True:
        linked = adapter.link_mark(run_id, lease_id)
        if linked is not None:
            return linked if tuple(linked) == expected else None
        if time.monotonic() >= deadline:
            return None
        sleep(0.05)


def launch(run_id, lease_id, issue, role, worktree, prompt, spawn=spawn, heartbeat_seconds=sv.HEARTBEAT_SECONDS,
           init_timeout=INIT_TIMEOUT, mark_timeout=MARK_TIMEOUT, sleep=time.sleep):
    if not LAUNCH_ENABLED:
        sv.fail("el lanzamiento supervisado está cerrado (#37, #41 y adaptadores pendientes); no se lanza")
    assignment = claim(run_id, lease_id, issue, role, worktree)
    env = dict(os.environ, BK_RUN_ID=run_id, BK_LEASE_ID=lease_id)
    try:
        proc = spawn(assignment, env, prompt)
    except (OSError, ValueError, subprocess.SubprocessError):
        update_claim(run_id, lease_id, outcome="spawn_failed")
        raise
    try:
        start = sv.process_start_time(proc.pid)
        cid = read_init(proc.stdout, init_timeout)
        update_claim(run_id, lease_id, pid=proc.pid, process_start=start, conversation_id=cid)
        if cid is None or start is None:
            update_claim(run_id, lease_id, outcome="no_init")
            sv.fail("el proceso no dio el init de stream-json; el lease sigue reservado")
        drain(proc.stdout)
        adapter = sv.HARNESS_ADAPTERS[assignment["harness"]]
        linked = wait_mark(adapter, run_id, lease_id, (proc.pid, start, cid), mark_timeout, sleep)
        if linked is None:
            update_claim(run_id, lease_id, outcome="no_mark")
            sv.fail("no apareció la marca de la sesión principal; el lease sigue reservado")
        sv.start_lease(run_id, lease_id, *linked)
        update_claim(run_id, lease_id, outcome="started")
        last = time.monotonic()
        while proc.poll() is None:
            sleep(0.05)
            if time.monotonic() - last >= heartbeat_seconds and proc.poll() is None:
                try:
                    sv.heartbeat_lease(run_id, lease_id, *linked)
                except (ValueError, OSError, subprocess.SubprocessError):
                    update_claim(run_id, lease_id, outcome="heartbeat_failed")
                    raise
                last = time.monotonic()
        exit_code = proc.wait()
        return {**sv.finish_lease(run_id, lease_id), "process_exit_code": exit_code}
    except BaseException:
        # Si se pierde el seguimiento, se detiene el proceso propio. El supervisor conserva el lease.
        if proc.poll() is None:
            stop(proc)
        raise


def main(argv):
    args = argv[1:]
    try:
        if args == ["gate"]:
            if not LAUNCH_ENABLED:
                sv.fail("el lanzamiento supervisado está cerrado (#37, #41 y adaptadores pendientes); no se lanza")
            return 0
        if len(args) != 7 or args[0] != "launch":
            print("uso: supervisor_launch.py gate | launch <run_id> <lease_id> <issue> <rol|-> <worktree> <prompt>",
                  file=sys.stderr)
            return 2
        _, run_id, lease_id, issue, role, worktree, prompt = args
        if not issue.isdigit():
            sv.fail("issue inválido")
        result = launch(run_id, lease_id, int(issue), None if role == "-" else role, worktree, prompt)
        print(json.dumps(result))
        return 0 if result["process_exit_code"] == 0 else 1
    except (ValueError, OSError, subprocess.SubprocessError) as exc:
        print(f"bk run: {exc}", file=sys.stderr)
        return 2


if __name__ == "__main__":
    raise SystemExit(main(sys.argv))
