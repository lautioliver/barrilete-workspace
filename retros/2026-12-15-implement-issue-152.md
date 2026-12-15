---
skill: implement-issue
issue: 152
pr: 161
area: infra
paths: lib/orca.sh, bin/bk, lib/handoff.py, hooks/codex_handoff.py, tests/test_orca_chat.sh
date: 2026-12-15
skill_sha: 6178344b6aed453e550d10ea5943573013ff79f4
model: sonnet
role: session
---
**Desvíos:** un test mío escribió `s1.json` en el estado real (`~/.cache/sketchybar/agents`) porque un `export A=… HOME=… B="$HOME/…"` expande `$HOME` antes de reasignarlo; lo borré (era mi fixture) y moví el estado al HOME temporal. Una mutación con `cp` a `$TMPDIR` vacío dejó `handoff.py` roto un momento; lo restauré.
**Decisiones no cubiertas:** el rojo no admite `tap_run` esperando 1, así que los casos de `bk name` que fallan van sin rojo propio. Dejé fuera el relanzado de cuenta del chat (es de #155).
**Lo que encontró la revisión:** el hook de Codex y `handoff.py` no tomaban `ORCA_TERMINAL_HANDLE` (corregido, con tests); tres notas menores sin cambiar.
**Propuesta:** una regla: en tests, nunca derivar rutas de `$HOME` dentro del mismo `export` que lo reasigna.
