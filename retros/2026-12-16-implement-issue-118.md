---
skill: implement-issue
issue: 118
pr: 165
area: infra
paths: scripts/agents, .claude/skills, bin/bk, AGENTS.md, docs
date: 2026-12-16
skill_sha: 996ded8a88aea8f43570588a2e45cdd590451409
model: opus
role: session
---
**Desvíos:** No corrí `/code-review`: en su lugar comparé cada archivo del PR con el tag v2.3.0 del kit y leí a mano las fusiones y lo propio. El primer worktree se borró desde la app de Orca con todo sin commitear y hubo que rehacer la actualización; la primera corrida de chequeos se hizo en otro directorio y no valía. Una corrida en segundo plano mía que no se cortó duplicó los chequeos en el mismo log.
**Decisiones no cubiertas:** Dos chequeos nuevos del kit fallan por archivos propios del proyecto que no incumplen nada: `test-worktree-lock.sh` no sigue variables (`$wt` en `bk chat --rama`, que ya apuntaba a `<repo>-wt/`) y `test-bitacora-add.sh` toma cualquier `bitacora.py` por el del kit (`lib/bitacora.py`). Adapté los archivos propios sin tocar los tests.
**Lo que encontró la revisión:** nada en las fusiones; el `find` que puse en `test_bitacora.sh` contaba también un `.pyc` viejo de `__pycache__` y se limitó a `lib/`.
**Propuesta:** que esos dos casos del kit miren solo rutas del kit cuando corren en un proyecto instalado (que el de la bitácora busque `scripts/agents/bitacora.py`). Commitear el resultado de `update.py` apenas se resuelven los conflictos, antes de correr chequeos largos.
