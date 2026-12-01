---
skill: implement-issue
issue: 98
pr: 102
area: none
paths: lib/learn.py, tests/test_learn_daily.sh, tests/test_learn_names.sh, README.md
date: 2026-12-01
skill_sha: 6178344b6aed453e550d10ea5943573013ff79f4
model: opus
role: session
---
**Desvíos:** el primer `red.sh` se rechazó: el id del caso estaba dentro del helper `check_eq` y no en una línea `tap_check` literal; reescrito y amend antes de seguir. Una corrida de test la frenó la baranda de tmux porque el texto de una firma de prueba nombraba el comando que mata procesos de tmux (solo datos, no corría nada); se cambió la firma.
**Decisiones no cubiertas:** el punto 2 del issue (barandas ya cubiertas) ya lo resolvía #97: las propuestas de la bandeja eran anteriores a ese filtro. En vez de inventar un filtro nuevo, se dejó dicho en el PR, se sacó el código muerto (`suggested_rule` de baranda, nombre especial de trabado) y se agregó cobertura con firmas reales. El issue no traía `area:`: se usó `area:infra` como #97.
**Lo que encontró la revisión:** `/code-review` sin bugs; señaló que el test de trabado cubría un solo proyecto, que faltaban barandas con firmas reales y que las propuestas viejas del vault quedan hasta que una persona las retire. Los dos primeros se corrigieron; el tercero va en el PR como acción humana.
**Propuesta:** al abrir un issue de filtro de ruido desde la bandeja, mirar `first_seen` de cada propuesta contra el commit del filtro vigente: evita pedir algo que ya está hecho.
