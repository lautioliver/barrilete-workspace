---
skill: implement-issue
issue: 85
pr: 87
area: api
paths: bin/bk, lib/herdr.sh, tests/test_codex_no_daemon.sh, README.md, codex/README.md
date: 2026-11-30
skill_sha: 6178344b6aed453e550d10ea5943573013ff79f4
model: opus
role: session
---
**Desvíos:** usé `git stash push` con etiqueta (SHA capturado, apply y drop) en lugar de un commit WIP, y lo deshice enseguida. El caso del `bk` del proyecto en Herdr apareció después del primer verde: lo agregué con su propio ciclo de rojo.
**Decisiones no cubiertas:** el issue pedía otra evidencia que no fuera el entorno del hook. `codex --no-daemon` lo resolvía más simple: lo probé con Codex real aislado (CODEX_HOME temporal, tmux -L) y la persona eligió el enfoque en el chat.
**Lo que encontró la revisión:** `/code-review`: un Codex anterior rechazaría `--no-daemon` y no abriría (se corrigió detectando la opción en `--help`); un caso del test que no podía fallar porque miraba todas las terminales; `codex/README.md` con el ejemplo viejo. Dos hallazgos previos quedaron fuera de alcance (el `read` de handoff con `session` vacío y `hd_relaunch_chat` con un chat de Codex).
**Propuesta:** en implement-issue, antes de diseñar la unión entre dos procesos, revisar el `--help` de la herramienta externa en busca de una opción que evite el problema.
