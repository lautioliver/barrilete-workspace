---
skill: implement-issue
issue: 150
pr: 157
area: infra
paths: bin/bk, lib/agents.py, lib/checks.sh, tests/test_backend_explicito.sh, tests/test_*.sh
date: 2026-12-14
skill_sha: 6178344b6aed453e550d10ea5943573013ff79f4
model: opus
role: session
---
**Desvíos:** verify.py corrió mientras editaba lib/checks.sh (lo lancé antes de terminar los arreglos de la revisión) y leyó un archivo a medias ("se: command not found"); hubo que correrlo de nuevo. El issue decía "10 tests" y fueron 35: la cifra salió de un grep de la planificación, no de correr los tests con la guarda.
**Decisiones no cubiertas:** el estado de salida de la guarda (3, para que tap.sh no lo tome como crash y el rojo no use tap_run esperando 1); cómo probar el criterio "checks.sh falla" sin tap_run esperando 1 (un caso estático sobre checks.sh más los casos de bk); el test_herdr que prueba el default apaga la guarda solo en su función plain. shellcheck de verify.py falla por avisos que ya estaban en los archivos tocados: se dejó documentado en el PR, no se arregló.
**Lo que encontró la revisión:** /code-review encontró que la guarda aceptaba el ~/.config/bk/backend del HOME real (en esta máquina dice herdr), así que test_context.sh y test_herdr_subagents.sh pasaban usando el backend real; mi corrida de checks pasó por eso mismo. Se corrigió con BK_TEST_REAL_HOME y un segundo rojo.
**Propuesta:** en implement-issue, al probar una guarda que depende del entorno, correr los checks también con la config de la máquina vacía (HOME limpio), no solo en la máquina de quien implementa.
