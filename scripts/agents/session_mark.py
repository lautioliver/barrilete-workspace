#!/usr/bin/env python3
"""Session mark: Claude Code hook that writes the session mark the supervisor reads (ADR-003, #39).

  SessionStart -> ${XDG_STATE_HOME:-~/.local/state}/bk/supervisor/sessions/claude-code-<session_id>.json with
                  schema, harness, session_id, pid (the PPID of the hook: the `claude` process), process_start
                  (ps -o lstart= with TZ=UTC, as supervisor.process_start_time), started_at, ended_at null and
                  run_id and lease_id (from BK_RUN_ID and BK_LEASE_ID, validated as supervisor.py does; null if
                  `bk` did not launch the session or the value is invalid).
  SessionEnd   -> completes ended_at of that session's mark, only if it is a valid mark of this same process.

Writes are atomic (temporary file + rename), the file is 0600 and the folder 0700. The mark alone proves
nothing: lib/harness_claude_code.py checks it against the live process. Only metadata is stored. The
registration in .claude/settings.json starts it with `exec`, so the PPID is the `claude` process.

It never blocks the agent: any error, or an input it does not understand, exits 0 without output.
"""
import json
import os
import sys
import tempfile

sys.path.insert(0, os.path.join(os.path.dirname(os.path.abspath(__file__)), "..", "..", "lib"))

HARNESS = "claude-code"


def env_id(sv, name):
    value = os.environ.get(name)
    try:
        sv.identifier(value, name)
    except ValueError:
        return None
    return value


def write_mark(sv, mark):
    sessions = os.path.join(sv.STORE_DIR, "sessions")
    sv.ensure_dir()
    os.makedirs(sessions, mode=0o700, exist_ok=True)
    os.chmod(sessions, 0o700)
    fd, tmp = tempfile.mkstemp(dir=sessions, prefix=".mark-tmp-")
    try:
        with os.fdopen(fd, "w") as f:
            json.dump(mark, f)
        os.replace(tmp, os.path.join(sessions, f"{HARNESS}-{mark['session_id']}.json"))
    except BaseException:
        try:
            os.unlink(tmp)
        except OSError:
            pass
        raise


def session_start(sv, hm, session_id, pid, process_start):
    current = hm.read_mark(HARNESS, session_id)
    if current and (current["pid"], current["process_start"]) == (pid, process_start):
        return  # same process and session: the first start stays (the oldest decides the link)
    write_mark(sv, {"schema": hm.MARK_SCHEMA, "harness": HARNESS, "session_id": session_id, "pid": pid,
                    "process_start": process_start, "started_at": sv.iso(), "ended_at": None,
                    "run_id": env_id(sv, "BK_RUN_ID"), "lease_id": env_id(sv, "BK_LEASE_ID")})


def session_end(sv, hm, session_id, pid, process_start):
    mark = hm.read_mark(HARNESS, session_id)
    if not mark or mark["ended_at"] is not None or (mark["pid"], mark["process_start"]) != (pid, process_start):
        return
    ended = sv.iso()
    if hm.instant(ended) < hm.instant(mark["started_at"]):
        ended = mark["started_at"]
    mark["ended_at"] = ended
    write_mark(sv, mark)


def main():
    entry = json.load(sys.stdin)
    if not isinstance(entry, dict):
        return
    event, session_id = entry.get("hook_event_name"), entry.get("session_id")
    if event not in ("SessionStart", "SessionEnd"):
        return
    import harness_marks as hm
    import supervisor as sv
    if not isinstance(session_id, str) or not sv.SESSION_ID.fullmatch(session_id):
        return
    pid = os.getppid()
    process_start = sv.process_start_time(pid)
    if pid <= 1 or not process_start:
        return
    (session_start if event == "SessionStart" else session_end)(sv, hm, session_id, pid, process_start)


if __name__ == "__main__":
    try:
        main()
    except BaseException:  # a hook never blocks the session
        pass
    sys.exit(0)
