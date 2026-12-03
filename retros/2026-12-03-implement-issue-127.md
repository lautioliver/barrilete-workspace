---
skill: implement-issue
issue: 127
pr: 132
area: none
paths: lib/insights.py, tests/test_insights_query.sh, bin/bk, README.md
date: 2026-12-03
skill_sha: 6178344b6aed453e550d10ea5943573013ff79f4
model: sonnet
role: session
---
**Desvíos:** el primer commit en rojo salió bien, pero la implementación quedó sin commitear mientras armaba los casos de la autorevisión, y `red.sh` rechaza un árbol sucio: tuve que rehacer el orden de commits (implementación, tests nuevos en rojo, arreglo). Además escribí los casos nuevos con `check_eq` y `red.sh` los rechazó («no está definido por una línea que agrega el commit»): se corrige con `[ … ]; tap_check $? "id"`.
**Decisiones no cubiertas:** `export --format csv` no puede llevar dos tablas: una por vez con `--table`. `--role sin-atribuir`. Qué es un harness «en uso» sin ingesta (solo Gemini, por heurística de carpeta). El issue pide «ingesta antes de cada consulta» y la revisión señaló que no hay comentario suyo que lo respalde: lo dejé como pregunta en el PR.
**Lo que encontró la revisión:** `summary --json` daba `cost_usd: 0.0` con todo sin tarifa (contradice N/D), fechas fuera de rango con traceback y `--since` > `--until` mudo, `--role` no aceptaba la etiqueta que imprime `breakdown`, un rollout sin `session_meta` salía como fork, `--help` tras el subcomando fallaba.
**Propuesta:** en la skill, decir que los casos que agrega una ronda de revisión se escriben ya con `tap_check` y que la implementación se commitea antes de agregar tests en rojo nuevos.
