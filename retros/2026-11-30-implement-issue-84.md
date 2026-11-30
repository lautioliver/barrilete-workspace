---
skill: implement-issue
issue: 84
area: infra
paths: [lib/learn.py, tests/test_learn_names.sh, README.md]
date: 2026-11-30
skill_sha: 6178344b6aed453e550d10ea5943573013ff79f4
model: opus
role: implementer
agent_sha: 6178344b6aed453e550d10ea5943573013ff79f4
---

- Dos rojos (47cf248 y cfc36c6, el segundo con los hallazgos de /code-review medium: 7 menores, 5 corregidos).
- Mutaciones a mano: al principio dos guardas redundantes (`taken` y `os.path.exists`) no tenían un caso propio; quedó solo la del disco.
- Desvío: abrí el PR antes de correr `verify.py`, y verify encontró shellcheck rojo (SC2154/SC2319, el patrón de tap.sh). El arreglo e38c0b3 llegó tarde: la persona mergeó #86 en 07df6d1 y el commit quedó fuera de main. Correr verify.py antes del push, como dice el paso 7.
- `tests` de verify.py falló una vez y pasó en la siguiente corrida sin cambios; no supe qué test fue.
