---
skill: implement-issue
issue: 136
pr: 138
area: none
paths: lib/insights.py, lib/insights_efficiency.py, tests/test_insights_efficiency.sh, README.md
date: 2026-12-04
skill_sha: 6178344b6aed453e550d10ea5943573013ff79f4
model: sonnet
role: implementer
agent_sha: 6178344b6aed453e550d10ea5943573013ff79f4
---
**Desvíos:** ninguno de fondo. Un `sed -i` sin sufijo en macOS falló y un `git commit` encadenado con `;` commiteó una versión previa de los tests: lo rearmé (reset soft) para que el commit rojo tenga los tests finales.
**Decisiones no cubiertas:** en efficiency no se puede pisar `args.project` con el proyecto de `--repo` (el filtro de consumo compara `project` exacto y los eventos guardan `proj#N`): guardé el resultado aparte y reusé `resolve_repo_project`. La rama de respaldo usa `metrics.BRANCH` tal cual.
**Lo que encontró la revisión:** 2 importantes sobre la rama de respaldo (cualquier prefijo, y no acepta `claude/<tipo>/N-`), no corregidos a propósito (misma regla que la atribución, lo pidió la persona): documentados en README y PR. Nits: dueño ignorado en `owner/repo` sin carpeta, ambigüedad antes de `--project` con `--refresh`, guarda de `--repo` solo en compare/efficiency, filas viejas sin backfill hasta el próximo `--refresh`.
**Propuesta:** el nombre de escenario (`scen sN`) se pisa fácil en tests largos: un contador automático evitaría el caso.
