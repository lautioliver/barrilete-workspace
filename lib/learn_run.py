"""Identidad de corrida y lock de `bk learn` / `bk lessons` (ws#76).

Una corrida es `bk learn --run <id>`, el id del orquestador (`YYYYMMDD-HHMM`). Al terminar bien deja una marca
en `<estado>/runs/<id>.json`; repetir el id no hace nada. Un `flock` en `<estado>/lock` protege lo que lee y
reescribe el vault (estado de offsets, eventos, lecciones): `learn` no espera (la próxima corrida retoma desde
los offsets) y `bk lessons accept|retire` esperan LOCK_WAIT.

Estado: BK_LEARN_DIR, o ~/.local/state/bk/learn.
"""
import contextlib
import fcntl
import json
import os
import re
import time

LOCK_WAIT = 10.0                      # s que esperan accept/retire por el lock
RUN_RE = re.compile(r"[A-Za-z0-9._-]{1,64}")


class Busy(Exception):
    """Otra corrida o revisión tiene el lock."""


def state_dir():
    return os.path.expanduser(os.environ.get("BK_LEARN_DIR") or "~/.local/state/bk/learn")


def valid_run(run):
    """Un id usable como nombre de archivo: sin barras, sin espacios, sin `..`."""
    return bool(RUN_RE.fullmatch(run or "")) and not run.startswith(".")


def marker(run):
    return os.path.join(state_dir(), "runs", f"{run}.json")


def done(run):
    return os.path.exists(marker(run))


def mark(run, info):
    """La marca de corrida terminada, atómica: o está entera o no está."""
    path = marker(run)
    os.makedirs(os.path.dirname(path), exist_ok=True)
    tmp = f"{path}.{os.getpid()}.tmp"
    with open(tmp, "w", encoding="utf-8") as f:
        json.dump(dict(info, run=run, at=time.strftime("%Y-%m-%dT%H:%M:%S%z")), f)
    os.replace(tmp, path)


def daily_marker():
    return os.path.join(state_dir(), "daily.json")


def daily_done(day):
    """¿Ya corrió la revisión diaria ese día (YYYY-MM-DD)? Sin marca, o con una ilegible, no."""
    try:
        with open(daily_marker(), encoding="utf-8") as f:
            return json.load(f).get("day") == day
    except (OSError, ValueError, AttributeError):
        return False


def mark_daily(day, info):
    """La marca del día, atómica. Solo la deja una corrida que terminó bien."""
    path = daily_marker()
    os.makedirs(os.path.dirname(path), exist_ok=True)
    tmp = f"{path}.{os.getpid()}.tmp"
    with open(tmp, "w", encoding="utf-8") as f:
        json.dump(dict(info, day=day, at=time.strftime("%Y-%m-%dT%H:%M:%S%z")), f)
    os.replace(tmp, path)


@contextlib.contextmanager
def lock(wait=0.0):
    """Lock exclusivo; con wait=0 falla enseguida con Busy. Lo suelta el sistema si el proceso muere."""
    os.makedirs(state_dir(), exist_ok=True)
    f = open(os.path.join(state_dir(), "lock"), "a+")
    deadline = time.monotonic() + wait
    try:
        while True:
            try:
                fcntl.flock(f, fcntl.LOCK_EX | fcntl.LOCK_NB)
                break
            except OSError:
                if time.monotonic() >= deadline:
                    raise Busy() from None
                time.sleep(0.05)
        yield
    finally:
        f.close()
