---
skill: implement-issue
issue: 156
pr: 166
area: none
paths: lib/orca.sh, bin/bk, tests/test_orca_hablar.sh, tests/orca_fake.py
date: 2026-12-16
skill_sha: 6178344b6aed453e550d10ea5943573013ff79f4
model: sonnet
role: implementer
agent_sha: 6178344b6aed453e550d10ea5943573013ff79f4
---
**Desvíos:** no corrí `/code-review` en esta ronda (corrección de tres hallazgos de una revisión ya publicada); verify.py y el CI en verde.
**Decisiones no cubiertas:** `bk handoff` y `bk bitacora` también escriben tras mirar la pantalla; les puse la misma guarda (`screen_ok`) aunque solo se probó `say` y `_drain`.
**Lo que encontró la revisión:** una pantalla ilegible contaba como «sin menú» y el Enter podía elegir una opción; `length > 0` medía el acumulador.
**Propuesta:** ninguna.
