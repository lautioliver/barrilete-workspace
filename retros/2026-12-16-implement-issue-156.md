---
skill: implement-issue
issue: 156
pr: 166
area: infra
paths: bin/bk, lib/orca.sh, tests/test_orca_hablar.sh, README.md
date: 2026-12-16
skill_sha: 6178344b6aed453e550d10ea5943573013ff79f4
model: sonnet
role: session
---
**Desvíos:** ninguno de fondo. El primer rojo necesitó un stub (return 0 en say/peek/watch con Orca) porque con el código real esos comandos salían con 1 y tap.sh lo cuenta como crash, no como caso fallido; los casos que esperan estado 1 se agregaron después del rojo.
**Decisiones no cubiertas:** `bk watch <agente>` con Orca es `bk go` (como en Herdr); sin agente dice que es de tmux. La skill no explica cómo sacar un rojo cuando el comando hoy falla con 1.
**Lo que encontró la revisión:** `/code-review` encontró que `or_screen` no unía las filas cortadas al ancho: un pie de menú partido no se reconocía y `bk say` mandaba el texto con Enter (el incidente del 2026-11-04). Arreglado con su propio rojo. También: `peek n` no trae historia en Orca (documentado) y `bk bitacora` sigue con tmux en Orca (preexistente, fuera de alcance).
**Propuesta:** en la skill, un párrafo sobre el stub "return 0" para rojos de comandos que hoy fallan con 1. Además, el guardrail frena un Bash cuyo heredoc contiene la cadena `bk say` aunque solo escriba un archivo: para tests de `say` conviene Write.
