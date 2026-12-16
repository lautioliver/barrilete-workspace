---
skill: implement-issue
issue: 162
pr: 163
area: none
paths: lib/branches.py, tests/test_branches_pr_abierto.sh, README.md
date: 2026-12-16
skill_sha: 6178344b6aed453e550d10ea5943573013ff79f4
model: sonnet
role: session
---
**Desvíos:** apliqué el arreglo antes del commit en rojo y tuve que revertirlo con un parche para commitear primero el test. `verify.py` no devolvió salida legible en esta sesión (corrió en segundo plano); la verificación fue `lib/checks.sh` (ok) y el CI del PR.
**Decisiones no cubiertas:** un PR abierto frena también el borrado a mano; sin red no se borra ni la rama local.
**Lo que encontró la revisión:** `/code-review`: remota huérfana si se borraba la local sin red (arreglado); nits sobre `gh` fresco por borrado y caché (no corregidos).
**Propuesta:** ninguna.
