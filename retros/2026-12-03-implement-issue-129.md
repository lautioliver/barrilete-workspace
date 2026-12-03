---
skill: implement-issue
issue: 129
pr: 134
area: none
paths: lib/usage.py, lib/stats.py, lib/insights.py, tests/test_insights_readers.sh, tests/test_hub.sh, docs/decisions/ADR-004-insights-consumo-de-tokens.md
date: 2026-12-03
skill_sha: 6178344b6aed453e550d10ea5943573013ff79f4
model: sonnet
role: implementer
agent_sha: 6178344b6aed453e550d10ea5943573013ff79f4
---
**Desvíos:** `verify.py` no corrió con el PR abierto (no repetí `pr-metadata`); `lib/checks.sh` falló una vez por el caso de tiempo de `test_insights_query.sh` con la máquina a carga 36 y no lo repetí en una máquina quieta. El caso del store roto salió de `/code-review`: su commit en rojo es aparte del principal.
**Decisiones no cubiertas:** el pie sin store da 0 en vez de caer a la caché (el issue manda no ingerir); lo dejé así y lo marqué en el PR. Las sesiones de `bk stats` salen de `session_id`, no de archivos de transcript. Para pasar shellcheck tuve que limpiar avisos viejos de `test_hub.sh`.
**Lo que encontró la revisión:** un store roto o tomado apagaba el pie (arreglado con caída a la caché y su test); `strptime` frágil en `claude_sessions` (arreglado); frase rota en el README (arreglada); pie vacío/desactualizado y la semántica de sesiones, explicados en el PR.
**Propuesta:** que `red.sh`/`verify.py` avisen cuando un cambio de lector rompe tests de otros archivos (test_hub, test_model_prices): los encontré recién en `checks.sh`, después de escribir el verde.
