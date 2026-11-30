---
skill: implement-issue
issue: 73
pr: 75
area: none
paths: lib/herdr_apv.py, tests/test_herdr_apv.sh, README.md
date: 2026-11-30
skill_sha: 6178344b6aed453e550d10ea5943573013ff79f4
model: opus
role: session
---
**Desvíos:** la rama salió del `main` local y no de `origin/main` (no usé `prepare.sh`): el PR tenía que llevar los commits de alt+v que entraron con `bk land` y nunca se pushearon. El issue lo abrí con `gh issue create` y no con la skill `create-issue`. En el primer cuerpo del PR puse que venían "siete commits de alt+v y tres más" haciendo una cuenta, sin mirar el log; eran ocho y dos. Lo corregí antes de mirar el CI.
**Decisiones no cubiertas:** qué hacer cuando lo propio de una sesión (entrado con `bk land`, sin PR) tiene que llegar a GitHub. La skill y AGENTS.md no lo dicen: hubo que abrir un issue y un PR que arrastra commits ajenos a ese issue. Sin label `area:`: ninguno de los tres (api, infra, docs) le corresponde a una vista de Herdr.
**Lo que encontró la revisión:** `/code-review low` no confirmó bugs. Planteó dos dudas (la columna del revisor y el tipo de `resource_number`), y las dos ya estaban cubiertas.
**Propuesta:** que `bk land` o el README digan cómo llega a GitHub lo que entró con land (hoy `main` local y `origin/main` divergen sin aviso), y que verify.py corra shellcheck solo sobre las líneas cambiadas o compare contra la base, para no frenar por avisos que ya estaban.
