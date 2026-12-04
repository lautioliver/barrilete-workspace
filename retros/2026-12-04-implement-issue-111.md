---
skill: implement-issue
issue: 111
pr: 139
area: api
paths: herdr/mods/hub/stats.js, lib/herdr_hub.py, lib/insights.py, lib/usage.py, lib/stats.py, lib/metrics.py
date: 2026-12-04
skill_sha: 6178344b6aed453e550d10ea5943573013ff79f4
model: sonnet
role: session
---
**Desvíos:** un `git stash -u` mío para comparar contra main (lo restauré al instante con apply + drop del SHA). El rojo lo escribí antes de implementar, con stubs; dos expectativas de mis tests estaban mal (29 días y no 28 por la zona horaria; `gh` caído no da error) y las corregí en el verde.
**Decisiones no cubiertas:** cómo reemplazar `metrics.json` (se lo pregunté a la persona); qué hace el pie sin store (dice cero); no borrar archivos del home. `tap.sh` prohíbe `tap_run` esperando 1 o 2: para un tema nuevo hace falta stub que salga con 0, la skill no lo dice claro.
**Lo que encontró la revisión:** carrera al cambiar de rango en la pestaña, pool que espera al fallar, `stale` descartado, separador `|` en la clave de sesión, timeout global de precios sin restaurar.
**Propuesta:** que `red.sh`/la skill documenten el patrón stub-que-sale-0 para comandos nuevos; y que `verify.py` no falle shellcheck por archivos que ya fallan en main.
