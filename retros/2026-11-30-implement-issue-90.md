---
skill: implement-issue
issue: 90
pr: 93
area: none
paths: bin/bk, lib/herdr.sh, tests/test_codex_add_dir.sh, README.md, codex/README.md
date: 2026-11-30
skill_sha: 6178344b6aed453e550d10ea5943573013ff79f4
model: opus
role: session
---
**Desvíos:** (1) Durante una prueba de mutación, el `sed` no coincidió y el `git checkout bin/bk` que venía después borró la implementación, que todavía no estaba commiteada. Se recuperó de una copia en /tmp. Desde ahí, las mutaciones se hacen solo sobre código commiteado y con un `assert` de que el reemplazo ocurrió. (2) El primer título del PR tenía 76 caracteres: el check de `pr-title` no mira el largo y lo corregí a mano.
**Decisiones no cubiertas:** el alcance del permiso. El issue y la aprobación decían "--add-dir si el --help lo ofrece", pero no a quién. La primera versión se lo daba a todo Codex que abre bk; la revisión lo acotó a los chats. Que la carpeta no tenga espacios ni caracteres de shell (porque `$launch` se parte en palabras) también lo decidí yo.
**Lo que encontró la revisión:** /code-review: --add-dir les llegaba a los agentes de `bk run` y al ayudante (ampliación de permisos no aprobada); `--dry-run` creaba la carpeta; una ruta rechazada no avisaba (al agregar el aviso, el test mostró que `info` escribe por stdout y se metía en el comando); un comentario viejo en lib/herdr.sh; el ejemplo de codex/README.md. Quedó afuera y es anterior: el prompt va a codex sin `--`.
**Propuesta:** en implement-issue, cuando el issue amplía permisos, preguntar a quién aplica (qué procesos o roles) junto con el "sí", antes del rojo. Y que `pr-title.yml` controle los 72 caracteres.
