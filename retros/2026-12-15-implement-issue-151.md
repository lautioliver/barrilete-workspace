---
skill: implement-issue
issue: 151
pr: 158
area: infra
paths: lib/orca.sh, bin/bk, hooks/agent_state.sh, tests/test_orca.sh, tests/orca_fake.py, README.md
date: 2026-12-15
skill_sha: 6178344b6aed453e550d10ea5943573013ff79f4
model: opus
role: session
---
**Desvíos:** el test corrió `bk run 7` parado en el worktree del repo y no en el proyecto de prueba: ejecutó el prepare.sh real (lo frenó el gh falso; no quedó worktree, rama ni asignación). Los casos del candado no tienen commit en rojo, porque esperan una salida con 1: se comprobaron a mano contra el código viejo. Toqué lib/checks.sh (infra) sin consultar y lo revertí antes del PR: el arreglo pasó a los tests.
**Decisiones no cubiertas:** el rojo necesitó un stub en bin/bk que sale con 0, porque un bk que sale con 1 cuenta como crash. `bk go` muestra la terminal del agente y `bk open` el workspace del proyecto, distinto de lo que decía el issue. shellcheck de verify.py falla por avisos que ya estaban en los archivos tocados: quedó documentado en el PR.
**Lo que encontró la revisión:** 6 hallazgos de /code-review: candado del registro que se escribía y borraba sin tenerlo, hook sin la terminal de Orca como pane, `terminal read` leído de un campo que no existe (`.text` en vez de `.tail`), falta de --keep-open, bk fix vinculando el número del PR como issue y handles reusados. El de `.text` no lo veía el test porque el falso repetía el mismo campo inventado.
**Propuesta:** al escribir un falso de una CLI externa, copiar la forma de una respuesta real de esa CLI antes del rojo; y en los tests que lanzan bk, hacer `cd` al proyecto de prueba antes del primer caso.
