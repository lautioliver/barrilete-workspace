---
skill: implement-issue
issue: 108
pr: 121
area: none
paths: lib/prices.py, lib/insights_store.py, lib/usage.py, lib/stats.py, lib/metrics.py, tests/test_model_prices.sh
date: 2026-12-02
skill_sha: 6178344b6aed453e550d10ea5943573013ff79f4
model: sonnet
role: implementer
agent_sha: 6178344b6aed453e550d10ea5943573013ff79f4
---
**Desvíos:** (1) Reescribí el commit en rojo (amend) para corregir dos errores de mis propios tests (un valor esperado mal calculado y un pipeline con `grep -c` que crasheaba) y volví a correr `red.sh`; el bloque del PR es el del sha nuevo. (2) Un `git stash` accidental sobre un archivo (pila compartida): lo recuperé con apply + drop por sha; no tocó otras sesiones. (3) El CI no corrió al abrir el PR: hizo falta cerrar y reabrir (con el sí de la persona); el commit vacío no alcanzó. (4) Intenté `pkill` de un checks.sh que había lanzado y el hook lo frenó; esperé a que terminara.
**Decisiones no cubiertas:** el issue no traía `area:` (usé `area:infra`); la semilla vale desde 1970-01-01 para que el historial de `bk stats` no pase a N/D; el lector de precios usa la semilla si no hay store (nunca crea el store); N/D por bucket (None) pero `cost_usd` total sigue numérico para no romper rail/monitor/hub.
**Lo que encontró la revisión:** `/code-review`: 4 consumidores de `by_project`/`by_model` (rail, herdr_hub, monitor, herdr_side) crasheaban con costo None; los arreglé y sumé un test (solo herdr_side tiene test). Quedaron sin corregir: monitor precia con la tarifa de hoy, cache de precios sin mirar WAL, `$0.00` en la pestaña Session de stats para bucket sin tarifa.
**Propuesta:** la skill podría decir que al cambiar un valor de retorno a `None`, se busque con grep a todos los consumidores antes del code-review; y que `checks.sh` tarda ~4 min (no entra en el timeout de 2 min de Bash: correrlo en background desde el principio).
