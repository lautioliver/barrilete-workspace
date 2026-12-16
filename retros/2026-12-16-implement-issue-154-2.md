---
skill: implement-issue
issue: 154
pr: 164
area: infra
paths: lib/agents.py, tests/test_orca_estado.sh, tests/orca_fake.py, README.md, docs/reference/modules.md
date: 2026-12-16
skill_sha: 6178344b6aed453e550d10ea5943573013ff79f4
model: sonnet
role: implementer
agent_sha: 6178344b6aed453e550d10ea5943573013ff79f4
---
**Desvíos:** no corrí `/code-review` sobre esta ronda: era una corrección acotada de hallazgos ya revisados; revisé el diff a mano.
**Decisiones no cubiertas:** el rojo de una ronda de corrección va en un commit nuevo y el bloque del PR se reemplaza por el de ese sha (la primera ronda queda en la prosa). Para las filas cortadas usé `tailRows.wrapped` de Orca, que no estaba documentado en el issue; lo vi en la salida real.
**Lo que encontró la revisión:** `or_live()` cacheaba para siempre (rompía `bk monitor`), filas cortadas sin unir y `tail` null sin manejar.
**Propuesta:** `red.sh` rechaza ids construidos en un `for`: la skill podría avisarlo; me costó una vuelta.
