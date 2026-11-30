---
skill: implement-issue
issue: 72
pr: 74
area: infra
paths: bin/bk, lib/sueltos.py, tests/test_sueltos.sh, README.md, AGENTS.md, docs/reference/
date: 2026-11-30
skill_sha: 6178344b6aed453e550d10ea5943573013ff79f4
model: sonnet
role: session
---
**Desvíos:** no se invocó `/code-review` ni `/security-review` (la persona pidió no abrir sesiones ni subagentes); se reemplazó por unas treinta mutaciones sobre el código, cada una hizo caer algún caso. El worktree `72` que ya existía desapareció a mitad de trabajo (rama vacía, probablemente el barrido de ramas) y se creó de nuevo desde `origin/main`, no desde el `main` local, que estaba atrasado.
**Decisiones no cubiertas:** ruta `~/.cache/bk/tmp/<ventana>-<azar>/`, vieja a los 7 días, sin ofrecer borrar, tamaño aparente con leyenda, `~/Documents/Codex` solo con `--codex`, comando nuevo `bk sueltos`; todas explícitas en el PR. También mover el lock del layout fuera de `TMPDIR` (con un `TMPDIR` por agente dejaba de excluir) y no tocar chats ni el lanzamiento supervisado.
**Lo que encontró la revisión:** nada externo todavía. En el camino: `tap_check $?` después de `[ … ]` rompe shellcheck (SC2319) en este repo, se usa `c=0; [ … ] || c=1`; un pipeline con `grep` sin coincidencia dentro de `$(…)` aborta el test por el ERR trap (hay que usar `trap - ERR`); `bk run` en un fixture exige un `origin`. El título del PR con `TMPDIR` al inicio falló `pr-title` (debe empezar en minúscula).
**Propuesta:** que `implement-issue` avise de la regla de minúscula en el título del PR y de los dos patrones de test de arriba, y que el barrido de ramas no borre un worktree recién creado sin commits propios.
