---
skill: implement-issue
issue: 25
pr: 62
area: api
paths: bin/bk, lib/agents.py, lib/herdr.sh, tests/herdr_fake.py, tests/test_herdr_remoto.sh, README.md, docs/reference/modules.md
skill_sha: 6178344b6aed453e550d10ea5943573013ff79f4
date: 2026-11-29
model: sonnet
role: implementer
agent_sha: 6178344b6aed453e550d10ea5943573013ff79f4
---
**Desvíos:** `/code-review` no se invocó porque está prohibido bajo `/orchestrate` (se declaró en el PR y en `self-review:` y se hizo la pasada manual con 5 pruebas de mutación aisladas).
**Decisiones no cubiertas:** En `bk ls` la columna de máquina muestra `local` para terminales de esta máquina y el nombre de `hc machine ls` para las remotas; al encolar un `bk say` remoto (`hc exec --on <m> bk say local/<ventana>`) se pasa `local/<ventana>` para que el `bk say` remoto no vuelva a consultar a otras máquinas ni falle si dos máquinas comparten nombre de ventana. Como el issue #25 no tenía etiquetas `type:` ni `area:`, se aplicaron `type:feature` y `area:api` en el PR #62.
**Lo que encontró la revisión:** La pasada de mutación aislada detectó que `prefer_asking` no estaba cubierto cuando una máquina tenía el agente repetido en `waiting` y la otra en `idle`; se agregó el caso correspondiente en `tests/test_herdr_remoto.sh`. Además, `shellcheck` en `verify.py` marcó advertencias preexistentes en `lib/herdr.sh` (`SC1010`, `SC2178`, `SC2034`), que se limpiaron en el mismo cambio.
**Propuesta:** En `lib/checks.sh` conviene redirigir `</dev/null` al ejecutar cada `tests/test_*.sh` (igual que hace la entrada `red` de `docs/agents-map.json`), para que correr `verify.py` desde una terminal con tty no bloquee en `choose_chat_provider` de `test_herdr.sh`.
