---
skill: implement-issue
issue: 110
pr: 135
area: api
paths: lib/insights.py, lib/insights_store.py, tests/test_insights_compare.sh, README.md, bin/bk
date: 2026-12-03
skill_sha: 6178344b6aed453e550d10ea5943573013ff79f4
model: sonnet
role: implementer
agent_sha: 6178344b6aed453e550d10ea5943573013ff79f4
---
**Desvíos:** el commit en rojo se reescribió tres veces (migración como stub, casos nuevos tras la code-review, y un arreglo del test que crasheaba en rojo por una clave faltante del export); las tres veces se volvió a correr `red.sh` y el sha del bloque es el último. El arreglo de shellcheck (arreglo `BA`, sacar `x=$(…)`) fue un commit aparte posterior al rojo, sin cambiar qué prueba cada caso.
**Decisiones no cubiertas:** el issue decía «tokens y costo por PR mergeado» pero el store no sabía qué PRs se mergearon ni cuándo, así que hizo falta schema (consulté y la persona aprobó dos tablas) y definir la unidad (issue con todos sus PRs); lo dejé explicado en el PR. Qué `area:` poner cuando el issue no tiene y `labels.yml` no tiene un área de CLI (puse `area:api`).
**Lo que encontró la revisión:** `/code-review` (9 hallazgos, 2 importantes): un hash que git no conoce se guardaba con la fecha de hoy sin avisar, y repetir una marca con otro `--at` se ignoraba; además solapamiento de períodos, precio del export contra la semilla, falta de aviso del límite de 1000 PRs y una columna `project` de las marcas que nada leía. Las mutaciones propias encontraron que un `gh` caído no tenía caso de aviso.
**Propuesta:** `red.sh` rechaza un caso nuevo que crashea porque falta una clave del código viejo (por ejemplo un `d["model_prices"]` en un helper de test): conviene que la skill avise que los helpers del test usen `.get` cuando leen la salida que el commit todavía no produce. Y shellcheck 0.11 da SC2319 en todos los `[ ]; tap_check $?` de un archivo entero si hay un `x=$(…)` en cualquier parte: vale una línea en `docs/guides` de tests bash.
