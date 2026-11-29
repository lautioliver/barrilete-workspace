---
skill: implement-issue
issue: 26
pr: 63
area: api
paths: bin/bk, lib/espacios.py, herdr/mods/agentes/, herdr/mods/menu/, tests/herdr_fake.py, tests/test_espacios_maquinas.sh, README.md, docs/reference/
skill_sha: 6178344b6aed453e550d10ea5943573013ff79f4
date: 2026-11-29
model: sonnet
role: implementer
agent_sha: 6178344b6aed453e550d10ea5943573013ff79f4
---
**Desvíos:** no se invocó `/code-review` porque está prohibido bajo `/orchestrate` (se hizo revisión manual y prueba aislada de 16 mutaciones). Además, la primera corrida se trabó en el paso 7 porque `verify.py` ejecutó `bash lib/checks.sh` con una PTY abierta sin `</dev/null` y un test interactivo quedó esperando stdin en `Proveedor del chat nuevo:`; se relanzó el subagente pasando `</dev/null`.
**Decisiones no cubiertas:** el issue #26 no tenía etiquetas `type:` ni `area:`, por lo que se asignaron `type:feature` y `area:api` según `.github/labels.yml`. En `Lista.state`, mientras `bk _espacios hosts` todavía no contestó y no hay caché local de hosts, no se sobreescribe una lista guardada que ya usa claves `@<hostname>`.
**Lo que encontró la revisión:** al correr `verify.py </dev/null` completo, `tests/test_herdr_epica.sh` y `tests/test_herdr_lineage.sh` fallaron porque mockean `Lista` solo con `section` y `railSection`, y `Agents.render` llamaba `this.lista.refreshHosts` directo; se movió el refresco adentro de `Lista.section(t, cx)` y `Lista.railSection(t, cx)` (cuando reciben `cx`), dejando toda la suite en verde.
**Propuesta:** hacer que `scripts/agents/verify.py` (o `lib/checks.sh`) pase `stdin=subprocess.DEVNULL` / `</dev/null` al correr los checks, para que ningún test cuelgue esperando entrada cuando el arnés abre una PTY.
