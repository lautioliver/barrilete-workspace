---
skill: implement-issue
issue: 107
pr: 122
area: none
paths: lib/insights_codex.py, lib/insights_store.py, tests/test_insights_codex.sh, tests/test_insights_codex_edge.sh
date: 2026-12-02
skill_sha: 6178344b6aed453e550d10ea5943573013ff79f4
model: sonnet
role: session
---
**Desvíos:** no corrió `verify.py` completo ni `lib/checks.sh` entero (el sistema mató el proceso por poca memoria; el resto era muy lento). Sin label `area:` (ninguno aplica). Migración 4 sin consulta previa (tabla aditiva del store propio): lo dejé como pregunta en el PR.
**Decisiones no cubiertas:** el issue dice «un evento por token_count» y el ADR-004 (decisión 9) dice `token_usage_record` primero; seguí el ADR. Agregar filas a un test viejo no vale como rojo (`red.sh` lo rechaza): los casos nuevos van en un archivo nuevo. Un crash (caso hostil) no puede ser rojo.
**Lo que encontró la revisión:** `/code-review`: un campo de tipo inesperado (ids no string, enteros > int64) abortaba toda la ingesta; modelo `null` en records sin turn_id; conciliación con clave `session_id` que se pisaba entre rollouts. Corregidos con rojo previo (salvo el hostil). Además, main ya estaba roto: #121 perdió las migraciones de #119 y #120.
**Propuesta:** que `implement-issue` avise que un test nuevo de un archivo existente se rechaza en el rojo.
