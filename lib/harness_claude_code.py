"""Claude Code adapter for the supervisor (ADR-003, contract merged in #55, 0364135).

Reads the session marks that Claude Code hooks write to
${XDG_STATE_HOME:-~/.local/state}/bk/supervisor/sessions/claude-code-<session_id>.json and never writes them.
A mark alone proves nothing: every answer is checked against the live process (PID and start time,
supervisor.process_state). Anything that cannot be verified is "unknown", which keeps the lease as it is.

Not registered in supervisor.HARNESS_ADAPTERS: registering it, the hooks that write the marks and the
launch through `bk run` wait for approval (#39, #42). Only the Python standard library.
"""
import os

import harness_marks as hm
import supervisor as sv

HARNESS = "claude-code"
PREFIX = HARNESS + "-"


def sessions_dir():
    return hm.sessions_dir()


def read_mark(session_id):
    """The validated mark of a session, or None if it is missing, unreadable or not trustworthy
    (the shared reader, harness_marks.read_mark)."""
    return hm.read_mark(HARNESS, session_id)


_instant = hm.instant


class ClaudeCodeAdapter:
    def session_state(self, session_id):
        """alive: mark without ended_at and its process alive with the same start time.
        absent: ended_at (SessionEnd ran) and the process gone or its PID reused.
        unknown: anything else, including SessionEnd with the process still alive, or the process gone
        without SessionEnd (Claude Code has an end event, so its absence is not proof)."""
        mark = read_mark(session_id)
        if mark is None:
            return "unknown"
        proc = sv.process_state(mark["pid"], mark["process_start"])
        if mark["ended_at"] is None:
            return "alive" if proc == "alive" else "unknown"
        return "absent" if proc == "absent" else "unknown"

    def link_mark(self, run_id, lease_id):
        """(pid, process_start, session_id) of the mark to link to a reserved lease, or None.

        Candidates: marks with this run_id and lease_id, without ended_at, whose process is alive. If
        that process also has an ended mark of this lease (a /clear or resume before the link), None.
        In Claude Code a subagent fires SubagentStart, not SessionStart, so it leaves no mark (ADR-003,
        "Enlace del lease"). Marks of more than one process, or a tie for the oldest, are ambiguous:
        None, and the lease stays reserved."""
        try:
            sv.identifier(run_id, "run_id")
            sv.identifier(lease_id, "lease_id")
        except ValueError:
            return None
        try:
            names = os.listdir(sessions_dir())
        except OSError:
            return None
        candidates, ended = [], set()
        for name in names:
            if not (name.startswith(PREFIX) and name.endswith(".json")):
                continue
            mark = read_mark(name[len(PREFIX):-len(".json")])
            if mark is None or mark["run_id"] != run_id or mark["lease_id"] != lease_id:
                continue
            if sv.process_state(mark["pid"], mark["process_start"]) != "alive":
                continue
            if mark["ended_at"] is not None:
                ended.add((mark["pid"], mark["process_start"]))
                continue
            candidates.append(mark)
        if not candidates or len({(m["pid"], m["process_start"]) for m in candidates}) > 1:
            return None
        # A session of this lease that ended while its process lives on (/clear, resume): the session
        # changed before the link, and ADR-003 keeps that unknown until verified. Not linked.
        if (candidates[0]["pid"], candidates[0]["process_start"]) in ended:
            return None
        candidates.sort(key=lambda m: _instant(m["started_at"]))
        if len(candidates) > 1 and _instant(candidates[0]["started_at"]) == _instant(candidates[1]["started_at"]):
            return None
        first = candidates[0]
        return first["pid"], first["process_start"], first["session_id"]
