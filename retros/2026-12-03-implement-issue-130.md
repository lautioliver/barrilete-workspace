---
skill: implement-issue
issue: 130
pr: 131
area: none
paths: tests/test_handoff.sh
date: 2026-12-03
skill_sha: 6178344b6aed453e550d10ea5943573013ff79f4
model: opus
role: session
---
**Desvíos:** sin commit en rojo (`sin tests:`): el bug era el propio test, así que no hay código de producción que haga fallar un caso nuevo. Lo reemplacé por mutaciones de `bin/bk` en checkouts temporales con rutas que contienen «claude» y «codex». Los casos siguen con el `ok`/`bad` del archivo y no con `tap_check` (#125), porque `test_handoff.sh` no carga `tap.sh`; lo decidió la persona en el chat. `/code-review low` no revisa archivos de tests, así que la pasada fue a mano.
**Decisiones no cubiertas:** `verify.py` corre `shellcheck` sobre el archivo entero, así que tocar una línea obliga a resolver los avisos viejos. Lo hice en un commit aparte, sin cambiar qué prueba cada caso. La skill no dice si eso entra en el alcance.
**Lo que encontró la revisión:** nada en el code-review. Mi propia mutación encontró un bug de mi primera versión: con `set -u`, bash leía `«$progs»` como la variable `progs»` (la `»` en UTF-8 pegada al nombre). Se arregló con `${progs}`. Solo se veía con el caso fallando.
**Propuesta:** que el paso 3 diga qué hacer cuando lo que se arregla es el test mismo (sin rojo posible): probar con mutaciones del código bajo prueba y poner la tabla en el PR. En los mensajes con `»` pegada a una variable, usar siempre `${var}`.
