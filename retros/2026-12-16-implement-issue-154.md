---
skill: implement-issue
issue: 154
pr: 164
area: infra
paths: lib/agents.py, lib/orca.sh, lib/context_hook.py, tests/test_orca_estado.sh, README.md
date: 2026-12-16
skill_sha: 6178344b6aed453e550d10ea5943573013ff79f4
model: sonnet
role: implementer
agent_sha: 6178344b6aed453e550d10ea5943573013ff79f4
---
**Desvíos:** ninguno grave. Corrí `lib/checks.sh` encadenado antes de `red.sh` y pasó el timeout de 120 s; el primer rojo salió inválido por olvidar `tap_done` en el test nuevo.
**Decisiones no cubiertas:** `bk ls` con Orca suma una columna ESTADO en vez de pasar a `agents.py list` (no rompe el formato que ya probaba test_orca.sh). El hook ya tomaba `ORCA_TERMINAL_HANDLE` desde #151, así que el criterio 1 quedó solo con test.
**Lo que encontró la revisión:** una consulta a `orca terminal list` por cada `chats()`/`windows()` y sin guarda de Orca colgado (arreglado con test); nits de lectura de pantalla, mensaje de backend y ubicación en README.
**Propuesta:** avisar en la skill que `red.sh` y `checks.sh` tardan minutos y van en segundo plano; y que un test bash nuevo termina con `tap_done`.
