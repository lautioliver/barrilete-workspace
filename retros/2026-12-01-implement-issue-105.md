---
skill: implement-issue
issue: 105
pr: 116
area: none
paths: lib/insights_store.py, tests/test_insights_store.sh, bin/bk, README.md
date: 2026-12-01
skill_sha: 6178344b6aed453e550d10ea5943573013ff79f4
model: sonnet
role: session
---
**Desvíos:** ninguno de fondo. El commit en rojo lleva un stub de `lib/insights_store.py` y la línea de despacho `insights)` en `bin/bk` para que los tests carguen. Reescribí dos expectativas del test en el verde (empate de output; fila sin cwd) tras decidir la regla; mantuve los ids del rojo.
**Decisiones no cubiertas:** `tap_run` prohíbe esperar 1 o 2 en el rojo, así que el lock ocupado sale con 0 y un mensaje; el empate de `output_tokens` conserva el evento existente; `area:` sin una opción que encaje (usé `area:api`).
**Lo que encontró la revisión:** migración no atómica (`with conn:` no abre transacción para DDL; arreglada con test), `cw5` sin clamp, conexión sin cerrar en error, `--json` con lock. Sin arreglar: DST en `day_totals`, reescritura de igual tamaño.
**Propuesta:** documentar en la skill que un test de red debe evitar `[ ] && [ ]; tap_check $?` (shellcheck SC2319) y que variables llenadas por `tap_run` necesitan inicializarse (SC2154).
