#!/usr/bin/env python3
"""Implementer guard: Claude Code PreToolUse hook (matcher Agent) that denies launching an implementer subagent
inside a supervised session (ADR-003, #39: an implementer is a process of its own that `bk` launches with its
own lease, never a subagent, which would share the PID and the lease of its parent).

"Supervised" is a session that `bk` launched with a lease: BK_RUN_ID or BK_LEASE_ID in the environment (a subagent
inherits them from its parent). Without them nothing changes: today `/orchestrate` still launches `sub` implementers
from the person's own session, until #42 moves them to `bk run`. Open question for the person: whether the
orchestrator session itself must also be denied once launching is enabled.

Only `implementer` and `implementer-light` are denied (compared without spaces or case). Exit 2 with the reason on
stderr denies, as guardrails.py does for Claude Code. Any input it does not understand passes (exit 0).
"""
import json
import os
import sys

IMPLEMENTERS = {"implementer", "implementer-light"}
TOOLS = {"Agent", "Task"}


def supervised():
    return bool(os.environ.get("BK_RUN_ID") or os.environ.get("BK_LEASE_ID"))


def main():
    entry = json.load(sys.stdin)
    if not isinstance(entry, dict) or entry.get("tool_name") not in TOOLS:
        return 0
    args = entry.get("tool_input")
    kind = args.get("subagent_type") if isinstance(args, dict) else None
    if not isinstance(kind, str) or kind.strip().lower() not in IMPLEMENTERS or not supervised():
        return 0
    print(f"Blocked by the supervisor (scripts/agents/implementer_guard.py): the {kind.strip()} subagent would "
          "share the PID and the lease of this session. An implementer is a process of its own that `bk` launches "
          "with its own lease (ADR-003). Do not look for another way: ask the person to launch it with `bk run`.",
          file=sys.stderr)
    return 2


if __name__ == "__main__":
    try:
        sys.exit(main())
    except Exception:  # an input it cannot read has nothing to deny
        sys.exit(0)
