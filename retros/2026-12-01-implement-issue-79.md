---
skill: implement-issue
issue: 79
pr: 100
area: infra
paths: bin/bk, tests/test_worktrees.sh, README.md, docs/reference/journeys.md
date: 2026-12-01
skill_sha: 6178344b6aed453e550d10ea5943573013ff79f4
model: sonnet
role: implementer
agent_sha: 6178344b6aed453e550d10ea5943573013ff79f4
---
**Desvíos:** ninguno de fondo. Tuve que rehacer la historia (reset suave) para que el commit en rojo tuviera la versión final del test.
**Decisiones no cubiertas:** el `prepare.sh` vendido en el repo es el del kit 2.1.0 (sin develop/ ni exit 75): lo dejé sin tocar (infra) y bk solo consume lo que informe. Qué hacer en `bk fix` con ramas sin issue o issues que prepare.sh rechaza: retoma solo si la rama ya tiene worktree.
**Lo que encontró la revisión:** /code-review: rama equivocada tras prepare.sh, fallback si prepare rechaza, dry-run que no validaba, tests con negativos débiles (todos corregidos); aviso del kit viejo documentado.
**Propuesta:** el expected-fail de un programa en un rojo (tap_run con estado 1 prohibido) obliga a un runner script; una receta en la skill ahorraría tiempo. Además test_handoff caso 33 falla en main sin relación.
