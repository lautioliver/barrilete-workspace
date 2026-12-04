---
skill: implement-issue
issue: 136
pr: 138
area: api
paths: lib/insights.py, lib/insights_efficiency.py, lib/insights_store.py, tests/test_insights_unit.sh
date: 2026-12-04
skill_sha: 6178344b6aed453e550d10ea5943573013ff79f4
model: sonnet
role: session
---
**Desvíos:** corregí el commit en rojo después de crearlo (rangos de fechas en hora local y un escape del JSON de prueba): rehice el commit y volví a correr red.sh sobre una copia, porque red.sh exige árbol limpio. Un caso nuevo (`--project`) se agregó tras /code-review con su propio rojo.
**Decisiones no cubiertas:** el issue no decía que pr_outcomes no alcanzaba (faltan título, reviews, abiertos): lo consulté y la persona aprobó la migración 7. Con `--refresh --project`, `--project` nombra los PRs de `--repo`.
**Lo que encontró la revisión:** `--project` en efficiency contaba PRs mergeados de otros proyectos; se perdió la unión de un PR a su issue por rama (documentada, no restaurada).
**Propuesta:** que red.sh pueda correr sobre HEAD con cambios sin commitear en otros archivos, o que la skill diga cómo (worktree temporal).
