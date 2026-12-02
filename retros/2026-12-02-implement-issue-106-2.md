---
skill: implement-issue
issue: 106
pr: 120
area: api
paths: lib/insights_attribution.py, lib/insights_store.py, tests/test_insights_attribution.sh, docs/decisions
date: 2026-12-02
skill_sha: 6178344b6aed453e550d10ea5943573013ff79f4
model: sonnet
role: implementer
agent_sha: 6178344b6aed453e550d10ea5943573013ff79f4
---
**Desvíos:** `red.sh` rechazó el segundo commit en rojo (filas nuevas en un test viejo), así que el bloque rojo del PR es solo el primero; las rondas siguientes se probaron a mano viendo fallar el test antes de arreglar. El caso `schema_version` del test del store cambió en el commit verde.
**Decisiones no cubiertas:** la ventana `created`–`closed` solo por worktree y no por comando/rama: se resolvió con una enmienda de ADR-004 decidida por la persona en el chat. Migración 3 depende de #119 (abierto).
**Lo que encontró la revisión:** carpeta dentro del repo de la tarea no atribuía; un primer mensaje `isMeta` tapaba el comando. Ambos corregidos con test.
**Propuesta:** que `red.sh` admita rondas extra de tests rojos sobre un test existente cuando son casos nuevos con id nuevo.
