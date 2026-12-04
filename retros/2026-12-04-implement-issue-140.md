---
skill: implement-issue
issue: 140
pr: 141
area: none
paths: lib/usage.py, lib/herdr_hub.py, lib/rail.py, herdr/mods/hub/stats.js, tests/test_insights_readers.sh
date: 2026-12-04
skill_sha: 6178344b6aed453e550d10ea5943573013ff79f4
model: sonnet
role: session
---
**Desvíos:** ninguno. El rojo se reescribió una vez (amend) porque un caso con `J … error` daba `nojson` y pasaba en rojo sin probar nada; red.sh lo detectó al no listarlo.
**Decisiones no cubiertas:** campo `error` siempre presente (null si sano); `bk tokens` reenvía `--json`; `prs_in_store` en `doctor` para distinguir «sin PRs» de «sin consumo». El issue no tenía `area:`: puse `area:api` (el repo solo tiene tres).
**Lo que encontró la revisión:** `except LookupError` tapaba un KeyError como «sin consumo hoy» (corregido con `NoEventsToday`); ADR-004 tenía la frase vieja del pie. Quedaron como notas: rail `$0.00` sin tarifa, `usage_today()` vs pie, monitor sin motivo.
**Propuesta:** en el rojo, avisar que un helper que imprime «nojson» por clave faltante no sirve para afirmar una clave nueva.
