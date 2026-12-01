---
skill: implement-issue
issue: 1
pr: 101
area: infra
paths: bin/bk, tests/test_fix_candado.sh, tests/fixtures/run_rc.sh, README.md
date: 2026-12-01
skill_sha: 6178344b6aed453e550d10ea5943573013ff79f4
model: sonnet
role: session
---
**Desvíos:** el PR dice `Refs #1` y no `Closes`, a pedido de la persona (solo el chequeo previo; las otras dos viñetas del issue dependen de preguntas abiertas). El segundo rojo (ea19e62) lo corrí con `red.sh` sobre ese commit y el PR lleva los dos bloques.
**Decisiones no cubiertas:** la skill no dice cómo asertar un `exit 1` en un test con `tap.sh` en el rojo: `tap_run out 1` está prohibido y un `|| true` también. Usé un script de fixture que termina siempre con 0 y deja `rc=N`; lo marqué en el PR para el revisor. Tampoco dice qué hacer con un issue donde parte de lo pedido está decidido y parte no.
**Lo que encontró la revisión:** `/code-review` marcó que el mensaje de `bk fix` decía «dueño vivo» también cuando `worktree-lock.sh` fallaba (lo corregí con test rojo), que faltaban casos (script que falla, `claim`, guardia de `bk run`) y la carrera entre leer y tomar el candado (no la cierro: depende de la pregunta 1 del issue). Un caso de `bk run` pasaba en vacío porque faltaba `origin` para el `git fetch`; lo vi porque el mensaje que buscaba no aparecía, no porque el test fallara.
**Propuesta:** que la skill diga cómo asertar un estado 1 en el rojo (o permita el fixture de `rc=`), y que pida comprobar que un caso «no lanza» vea antes la llamada que debería prohibir (mirar el log), para no pasar en vacío.
