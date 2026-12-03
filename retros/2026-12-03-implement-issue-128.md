---
skill: implement-issue
issue: 128
pr: 133
area: api
paths: lib/insights_efficiency.py, lib/insights.py, lib/metrics.py, bin/bk, tests/test_insights_efficiency.sh, README.md
date: 2026-12-03
skill_sha: 6178344b6aed453e550d10ea5943573013ff79f4
model: sonnet
role: session
---
**Desvíos:** el commit con los casos nuevos tras el code-review mezcló tests e implementación (`git add -A`); el rojo original (642559a) quedó limpio. Pegué el PR con `verify.py` en curso y `gh pr checks --watch` sin checks de CI.
**Decisiones no cubiertas:** cómo tratar un issue con varios PRs (una fila, la del último mergeado, con retrabajo aparte), si `tokens` cuenta la caché leída (sí, decisión 7) y que `bk metrics` ingiera antes de consultar; las dejé en el PR para que las mire la persona.
**Lo que encontró la revisión:** `/code-review`: filas sin tarifa como $0.00 y percentiles con ceros, inicio del PR corrido por `--since`, conteo de PRs sin consumo, falta de test del precio por día. Todo con test rojo antes del arreglo. Un test de timing de `test_insights_query.sh` falló una vez bajo carga (599 s) y pasó solo.
**Propuesta:** que `verify.py` corra los tests de timing aparte o avise cuando la carga los vuelve poco fiables.
