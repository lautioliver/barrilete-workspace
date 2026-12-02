---
skill: implement-issue
issue: 106
pr: 120
area: api
paths: lib/insights_attribution.py, lib/insights_store.py, tests/test_insights_attribution.sh, tests/test_insights_store.sh, docs/decisions/ADR-004-insights-consumo-de-tokens.md
date: 2026-12-02
skill_sha: 6178344b6aed453e550d10ea5943573013ff79f4
model: sonnet
role: implementer
agent_sha: 6178344b6aed453e550d10ea5943573013ff79f4
---
**Desvíos:** Ronda extra sobre un PR ya abierto (tarea relanzada con el issue comentado): no hubo `prepare.sh` ni commit en rojo nuevo; los tests nuevos van en un test viejo, así que `red.sh` los rechazaría y el bloque rojo del PR sigue siendo el de la primera ronda. Tampoco corrí `/code-review` ni esperé el CI del PR (cerré con `bk done` tras `lib/checks.sh` en verde); la retro quedó para después y la guardé recién cuando me la pidieron.
**Decisiones no cubiertas:** Con varias tareas del mismo número, comando y rama dan `ambiguous` (antes lo decidía la ventana); lo agregué yo y lo documenté en la enmienda del ADR, a confirmar. La migración quedó en la 3 con la 2 vacía porque #119 todavía no está en main; `migrate()` recorre por versión, pero una base ya en 3 no aplicaría una 2 que llegue después.
**Lo que encontró la revisión:** Sin `/code-review` esta ronda. Los bloqueantes de la ronda anterior (ventana por vía, orden de migraciones, test del `CHECK` de `level`) están resueltos; el test del `CHECK` lo probé fallando al sacarlo.
**Propuesta:** Un `git checkout <archivo>` para deshacer una mutación pisó mi edición sin commitear: commitear antes de mutar, o mutar en una copia.
