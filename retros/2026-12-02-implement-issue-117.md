---
skill: implement-issue
issue: 117
pr: 119
area: none
paths: lib/insights_store.py, tests/test_insights_store.sh, README.md
date: 2026-12-02
skill_sha: 6178344b6aed453e550d10ea5943573013ff79f4
model: sonnet
role: session
---
**Desvíos:** el primer commit en rojo usaba `check_eq` y `red.sh` lo rechazó (exige `tap_check` con id literal en la línea nueva): reescribí los casos y rehice el commit. Después, `sed -i` sin sufijo falló en macOS y lo rehice con python. `lib/checks.sh` tardó ~340 s y lo lancé dos veces (una quedó colgada en segundo plano).
**Decisiones no cubiertas:** el issue no tenía `area:` y `area:cli` no existe en `labels.yml`: usé `area:api` y lo dije en el PR. El test de permisos pasa también sin el cambio (no hay código nuevo que borrar); lo dejé porque el criterio 2 lo pide, y lo expliqué en el PR.
**Lo que encontró la revisión:** `/code-review` (5): los eventos se acumulaban en memoria durante todo el archivo (arreglado: se bajan a la base por bloque), el tope del test era 1 MiB y no `BLOCK` (arreglado), la línea final sin salto nunca se ingesta (ya era así, #109), `occurred_at` NULL queda fuera de la normalización, y el test de permisos no cubre código nuevo.
**Propuesta:** documentar en la skill que el commit en rojo necesita `tap_check` literal por caso (no helpers como `check_eq`), y que `lib/checks.sh` supera los 120 s: correrlo en segundo plano desde el principio.
