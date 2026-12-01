---
skill: implement-issue
issue: 80
pr: 99
area: infra
paths: lib/sueltos.py, tests/test_sueltos_modelo.sh, tests/test_sueltos.sh, README.md, bin/bk
date: 2026-12-01
skill_sha: 6178344b6aed453e550d10ea5943573013ff79f4
model: sonnet
role: implementer
agent_sha: 6178344b6aed453e550d10ea5943573013ff79f4
---
**Desvíos:** ninguno de fondo. No me pasaron retro_sh, agent_sha ni skill_sha: usé la copia de origin/main.
**Decisiones no cubiertas:** el ADR-008 y su enmienda no están en este repo; contrasté contra el cleanup.sh de origin/main del kit (a2466d6) y no contra el cleanup.sh local, que es viejo. Un worktree anidado (feat/x) cuenta como suelto sin clasificarlo, porque el cleanup del kit solo mira hijos directos. Con gh caído se lista "sin leer" en vez de marcar suelto.
**Lo que encontró la revisión:** /code-review medium: timeout de gh por cada rama si gh está caído (arreglado), texto de PR inexistente (arreglado); dos "importantes" salieron de comparar con el cleanup.sh local viejo, no con el del kit (documentado en el PR).
**Propuesta:** que el prompt del orquestador diga contra qué cleanup.sh/ADR contrastar cuando el repo tiene una copia vieja del kit.
