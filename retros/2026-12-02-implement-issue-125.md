---
skill: implement-issue
issue: 125
pr: 126
area: none
paths: AGENTS.md
date: 2026-12-02
skill_sha: 6178344b6aed453e550d10ea5943573013ff79f4
model: opus
role: session
---
**Desvíos:** no corrí `/security-review` aunque `AGENTS.md` es una ruta sensible: el cambio son dos líneas de texto sin auth, secretos ni datos, así que la revisión la hice a mano y lo dice el PR. Tampoco hay commit en rojo (`sin tests:`, solo docs).
**Decisiones no cubiertas:** el issue pedía tocar `.claude/skills/implement-issue/SKILL.md`, que es un archivo del kit (`.agent-kit.json`): no lo toqué, porque la próxima actualización lo pisaría. La skill no dice qué hacer cuando el alcance de un issue cae sobre un archivo del kit. El check opcional («a decidir» en el issue) quedó como pregunta en el PR. La regla de `AGENTS.md` la validé antes con un rojo descartable (`red.sh` exit 0).
**Lo que encontró la revisión:** nada (`/code-review` low sobre el diff: solo docs).
**Propuesta:** que el paso 2 de implement-issue diga que, si el issue nombra un archivo registrado en `.agent-kit.json`, el cambio va al kit (issue en barrilete-kit) o a un archivo propio del proyecto, nunca a la copia local. Además, `verify.py` falla en `tests` mientras `origin/main` esté roto (#124): la skill podría pedir comparar con `origin/main` antes de dar una falla como propia.
