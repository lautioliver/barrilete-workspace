---
skill: implement-issue
issue: 39
pr: 68
area: none
paths: scripts/agents/session_mark.py, scripts/agents/implementer_guard.py, .claude/settings.json, tests/test_claude_code_hooks.sh, README.md, AGENTS.md, docs/
date: 2026-11-29
skill_sha: 6178344b6aed453e550d10ea5943573013ff79f4
model: opus
role: session
---
**Desvíos:** el PR #68 cubre solo una parte de #39 (hooks de marca de sesión y freno del implementador), por eso usa `Refs #39` y no `Closes`; falta registrar el adaptador en `HARNESS_ADAPTERS`, el ciclo de lease con harness falso y ver un `SessionStart` y un `deny` de Claude Code real. La aprobación para tocar la ruta sensible `.claude/settings.json` consta solo en el chat de la sesión (relayada desde Codex), no en un comentario del issue o del PR como pide AGENTS.md.
**Decisiones no cubiertas:** el freno de `implementer_guard.py` se limita a sesiones con `BK_RUN_ID` o `BK_LEASE_ID`; si también debe aplicar a la sesión de quien orquesta quedó como pregunta abierta en el PR, igual que si hace falta un issue para podar las marcas de sesión. El registro en `.claude/settings.json` se hizo aditivo (sin tocar `guardrails.py` ni `task_events.py`).
**Lo que encontró la revisión:** `verify.py` sale con 1 solo por `tests/test_herdr_confirm.sh` y `tests/test_herdr.sh` (flujo `bk say`), que fallan igual en `origin/main` df782f9 (probado en un worktree desechable); no son de #68. Cada control de los 49 casos de `tests/test_claude_code_hooks.sh` se probó por mutación en copia temporal.
**Propuesta:** que `implement-issue` diga cómo dejar asentada una aprobación de ruta sensible que llega por otra sesión o harness (pedir que la persona la comente en el issue antes de abrir el PR), y que `verify.py` distinga las fallas que ya están en `main` de las que trae la rama.
