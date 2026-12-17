# Decisiones (ADRs) — barrilete-workspace

Un ADR (Architecture Decision Record) registra una decisión **difícil de revertir**: de producto, de datos, de dinero, de infraestructura o legal. Explica el porqué para que nadie la deshaga sin saberlo.

## Cuándo escribir uno

- Cambia el modelo de datos de forma que no se deshace con un revert.
- Fija una regla de negocio que otros van a dar por sentada.
- Elige un proveedor, un stack o una topología.
- Contradice o reemplaza un ADR anterior.

No hace falta ADR para cosas que se revierten con un PR sin costo.

## Formato

- Archivo: `ADR-NNN-<tema-en-kebab>.md`, número correlativo de tres dígitos. Nunca se reutiliza un número.
- Partir de [`ADR-000-template.md`](ADR-000-template.md).
- Estado: `Propuesto` → `Aceptado (AAAA-MM-DD)` → opcionalmente `Reemplazado por ADR-NNN`.
- Un ADR aceptado no se reescribe. Si cambia, se agrega una sección `## Enmienda AAAA-MM-DD` o se escribe un ADR nuevo que lo reemplace.
- ADRs del kit (los que explican cómo es el kit, no el producto): línea `Ámbito: kit` debajo de `## Estado`. El init (completo y `--small`) los borra, y borra sus líneas de los índices (bloques `<!-- template:start -->` … `<!-- template:end -->`). Los ADRs de un proyecto no la llevan.
- Los ADRs del kit que se instalan (explican una regla que los scripts y las skills del kit aplican a tu proyecto, por ejemplo cómo se valida un test en rojo) viven en `docs/decisions/kit/`, con su propia numeración (`kit/ADR-002-…`). Los ADRs del proyecto van en `docs/decisions/` y se numeran desde `ADR-001`, sin saltos: las dos numeraciones no chocan, y una actualización del kit puede traer o enmendar sus ADRs sin tocar los tuyos. No se editan los de `kit/`: si el proyecto necesita otra regla, escribe su propio ADR que refiere al del kit. Una mención `ADR-NNN` vale si ese número existe en cualquiera de las dos carpetas, y el índice lista cada ADR con su ruta (`decisions/kit/ADR-002-….md`).
- Reglas numeradas (`R-1`, `R-2`…) cuando el código o los tests las van a citar.

## Al aceptar un ADR

1. Sumarlo al índice en `docs/README.md` y en `docs/llms.txt`.
2. Si cambia una regla ya definida, el PR lleva el label `business-logic`.
3. Si contradice código existente, abrir el issue para alinear el código (skill `create-issue`).

## ADRs del proyecto

- [ADR-001 — La lista de espacios compartida entre máquinas](ADR-001-lista-de-espacios-entre-maquinas.md) (propuesto; sin código desde el 2026-12-16: era de la barra de Herdr, que salió del repo)
- [ADR-002 — Retroalimentación local del ruteo de agentes](ADR-002-retroalimentacion-del-ruteo-local.md) (propuesto)
- [ADR-003 — Supervisión local, bus de coordinación y leases globales](ADR-003-supervision-local-y-leases.md) (propuesto)
- [ADR-004 — BK Insights: consumo de tokens por proveedor, evento normalizado y atribución](ADR-004-insights-consumo-de-tokens.md) (propuesto)

Los del kit están en [`kit/`](kit/).
