---
skill: implement-issue
issue: 172
pr: 177
area: infra
paths: githooks/reference-transaction, tests/test_main_hook_fetch.sh, README.md
date: 2026-12-17
skill_sha: 996ded8a88aea8f43570588a2e45cdd590451409
model: sonnet
role: implementer
agent_sha: 6178344b6aed453e550d10ea5943573013ff79f4
---
**Desvíos:** el coordinador no contestó el ask sobre el agujero de mover origin/main a mano; la persona eligió A (aceptarlo) después. Etiqueté el PR type:bug al principio y lo corregí a type:feature (el del issue).
**Decisiones no cubiertas:** cómo probar el caso "permitido" sin que un rechazo del hook sea un crash para tap.sh: git corre desde `python3 -c` (sale 0, imprime rc). `git update-ref` sin valor viejo manda old en ceros: el hook usa el valor actual de main.
**Lo que encontró la revisión:** 3 nits: push a mano a origin/main (documentado), remoto fijo en `origin` (documentado), guardas en ceros sin test (redundantes).
**Propuesta:** documentar en red-per-runner un patrón para probar casos "permitido" de hooks que rechazan con estado distinto de cero.
