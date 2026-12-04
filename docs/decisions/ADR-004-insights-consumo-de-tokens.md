# ADR-004 — BK Insights: consumo de tokens por proveedor, evento normalizado y atribución

## Estado

Propuesto

Origen: [#104](https://github.com/lautioliver/barrilete-workspace/issues/104), primer issue de la épica [#103](https://github.com/lautioliver/barrilete-workspace/issues/103) (medir el consumo de tokens por trabajo aceptado). Las decisiones 1–6 las tomó `@lautioliver` en el chat el 2026-11-30; la matriz por proveedor sale de muestras reales de esta instalación, relevadas el 2026-12-01 (Claude Code 2.1.333, Codex 0.172.0 y rollouts de 0.169.0).

## Contexto

Hoy hay tres lectores distintos de los mismos transcripts de Claude Code (`lib/usage.py`, `lib/stats.py`, `lib/metrics.py`), cada uno con su caché y sus reglas de deduplicación, y precios escritos a mano sin fecha. Codex solo se lee para el contexto (`lib/codex_usage.py`). Dos hechos fuerzan a decidir ahora:

- **Claude Code borra los transcripts a los 30 días.** Lo que no entre a un store propio se pierde.
- **Los dos proveedores no cuentan igual.** En Claude la caché va aparte de `input_tokens`; en Codex `input_tokens` ya la incluye. Sumar los campos sin mirar eso cuenta dos veces o cambia el orden de magnitud.

Este ADR fija las reglas de lectura, el contrato del evento y la atribución, para que los issues siguientes (#105 en adelante) implementen sin reinterpretar. No agrega código.

## Decisión

Las decisiones 1–6 son las de la épica (2026-11-30). Las 7–9 las propuso el agente para poder implementarlas y `@lautioliver` las aceptó el 2026-12-01 en el chat de la sesión orquestadora (comentario de #104); la parte de la 1 sobre las cachés propias la decidió `@lautioliver` el 2026-12-02 (ver abajo).

1. **`bk insights` es la evolución de `bk metrics`** (que queda como alias); `bk tokens` y `bk stats` leen el mismo store. Una sola fuente de tokens y costo; las cachés propias de los lectores **no se borraron cuando `bk tokens` y `bk stats` pasaron a leer el store** (#129): `usage-<fecha>.json` y `stats.json` siguieron escribiéndose porque `lib/herdr_hub.py` las leía directo, y **se borraron en #111**, cuando el hub pasó al store, junto con la de `bk metrics` (`~/.cache/bk/metrics.json`): ya no se escriben ni se leen (los archivos viejos no se tocan; solo `stats.json`, si existe, lo sigue leyendo el backfill del store) y sin store no hay números de reserva (el pie dice cero, `bk stats` sale con 1). Decidido por `@lautioliver` en el chat, 2026-12-02 (esto cierra la propuesta de la decisión) y en un comentario de #111 (2026-12-02: las tres cachés se borran en #111); cómo reemplazar la de `bk metrics` (sin caché propia: `efficiency` lee los PRs de `pr_outcomes` sin red, como `compare`, y solo con `--refresh` los trae de gh; el hub nunca usa la red y guarda su resultado 60 s; ajustado en #136) lo decidió `@lautioliver` en el chat de #111, 2026-12-04.
2. **La atribución es solo inferida en el MVP**, con tres niveles visibles: `direct`, `inferred`, `unattributed` (ver *Atribución*). Anotar el `session_id` en `task_events.py` (ruta sensible, enmienda de kit/ADR-005) queda para otro issue, con aprobación aparte.
3. **El store es `${XDG_STATE_HOME:-~/.local/state}/bk/insights/usage.db`**: SQLite de la biblioteca estándar, permisos 0600, sin retención (solo metadatos), con `schema_version` y migraciones hacia adelante. El backup es `bk insights export`.
4. **Se importan los 60 días de la caché de `bk stats` como `quality: backfill`**, sin sesión ni atribución.
5. **La unidad «aceptado» es el PR mergeado.** Un issue con varios PRs suma todos; los PRs cerrados sin merge cuentan como retrabajo.
6. **La UI es una pestaña Insights en el hub de alt+u**, alimentada por `bk _hub`, sin pantalla nueva.
7. **Una columna significa lo mismo para todos los proveedores:** `input_tokens` es la entrada **sin** cachear, `cache_read_tokens` lo leído de la caché, `cache_write_tokens` lo escrito en la caché, `output_tokens` lo que el proveedor reporta como salida **incluyendo** el razonamiento, y `reasoning_tokens` es la parte de `output_tokens` que fue razonamiento (informativa, no se suma de nuevo). Cada adapter traduce a eso (ver la matriz). Total de un evento = `input + cache_read + cache_write + output`, con los desconocidos fuera de la suma.
8. **La identidad del evento es la del proveedor, no la del archivo.** `event_id` = `claude:<message.id>` o `codex:<response_id>`. Reingestar escribe con `INSERT … ON CONFLICT` sobre `event_id`: no duplica, y si el evento ya existe se queda con el de mayor `output_tokens` (el streaming de Claude va creciendo) y con la `quality` más fuerte (`reported` > `derived` > `backfill`).
9. **Un adapter no mezcla dos fuentes para la misma llamada.** Cuando hay `token_usage_record`, se usan esos y los `token_count` se ignoran; los `token_count` dan eventos `derived` solo en los tramos anteriores al primer record (o en un rollout sin ninguno), sin sumar nunca los dos. El `event_id` de un `derived` es `codex:<session_id>:<ordinal del token_count en el archivo>`; Un fork (`forked_from_id`) podría arrancar con el acumulado del padre y contarlo de nuevo: **no observado** (los 5 rollouts bifurcados de esta instalación no lo hacen), así que no hay regla; `doctor` informa si un fork empieza con un acumulado mayor que su primera llamada.

## Matriz por proveedor

Medida en esta instalación el 2026-12-01. «n» es el total de filas o eventos mirados, no una muestra elegida.

### Claude Code — `~/.claude/projects/**/*.jsonl`

Una fila `type: "assistant"` trae `message.usage`, `message.id`, `message.model`, `requestId`, `sessionId`, `cwd` y `timestamp`.

| Campo de `message.usage` | Qué es | Inclusivo o excluyente | Va a |
|---|---|---|---|
| `input_tokens` | entrada que **no** vino de la caché ni se escribió en ella | excluye la caché | `input_tokens` |
| `cache_read_input_tokens` | entrada leída de la caché | aparte de `input_tokens` | `cache_read_tokens` |
| `cache_creation_input_tokens` | entrada escrita en la caché | aparte de `input_tokens`; es la suma de `cache_creation.ephemeral_5m_input_tokens` y `ephemeral_1h_input_tokens` (163.096 de 163.096 filas) | `cache_write_tokens` |
| `output_tokens` | salida, razonamiento incluido: `output_tokens_details.thinking_tokens` nunca lo supera (154.331 de 154.331 filas con el campo) | inclusivo | `output_tokens` |
| `output_tokens_details.thinking_tokens` | parte de la salida que fue razonamiento | contenido en `output_tokens` | `reasoning_tokens` |
| `iterations[]`, `speed`, `service_tier`, `server_tool_use` | desglose por iteración y metadatos del pedido | no son tokens que sumar: cuando trae una sola iteración, esa repite los totales de la fila (154.279 de 154.279 comparadas) | no se leen en el MVP |

Cómo se deduplica:

- **Una fila por bloque de contenido, no por mensaje.** 163.096 filas con uso corresponden a 85.125 `message.id`; 58.643 ids se repiten (hasta 30 filas) y todos comparten `requestId`. La entrada y la caché no cambian entre repeticiones (0 casos); `output_tokens` crece en 254 ids (el streaming) y **la última fila siempre es la máxima**. Se cuenta un evento por `message.id`, con el mayor `output_tokens`, y `occurred_at` es el de esa fila.
- **La deduplicación es global, no por archivo.** 41 ids aparecen en más de un archivo: una sesión retomada copia el historial. Dedupe por archivo contaría esos mensajes dos veces.
- **Los subagentes viven en otro archivo** (`<proyecto>/<sesión>/subagents/agent-<id>.jsonl`, `isSidechain: true`, `agentId`) y su `sessionId` es el de la sesión que los lanzó. 1.181 de los 1.950 archivos son de subagentes (49.337 de las filas con uso). Se leen igual y su consumo cuenta en la sesión madre; el `agentId` no se guarda en el MVP.
- **`model: "<synthetic>"` se descarta** (119 filas, uso en cero y sin `iterations`).
- **Modelo:** el de `message.model` del evento (en esta instalación: `claude-opus-5-5`, `claude-sonnet-5-5`, `claude-fable-5-2`, `claude-haiku-5-5` y otros anteriores). `quality: reported`.

### Codex — `~/.codex/sessions/**/rollout-*.jsonl`

Un rollout trae, por cada llamada al modelo, un `token_usage_record` y un `event_msg` de tipo `token_count`. El primero tiene `response_id`, `turn_id`, `session_id` y `usage`; el segundo, `total_token_usage` (acumulado del hilo) y `last_token_usage` (la llamada).

| Campo | Qué es | Inclusivo o excluyente | Va a |
|---|---|---|---|
| `input_tokens` | entrada total de la llamada | **inclusivo**: contiene `cached_input_tokens` (`cached ≤ input` en 4.288 de 4.288) | `input_tokens − cached_input_tokens` |
| `cached_input_tokens` | parte de la entrada leída de la caché | contenido en `input_tokens` | `cache_read_tokens` |
| `cache_write_input_tokens` | escritura en caché | **sin verificar**: vale 0 en las 4.288 muestras, así que no se sabe si está dentro o fuera de `input_tokens` | `cache_write_tokens` tal cual (hoy siempre 0) |
| `output_tokens` | salida, razonamiento incluido: `reasoning ≤ output` en 4.288 de 4.288 y `last_usage_includes_reasoning` es `true` en todas | inclusivo | `output_tokens` |
| `reasoning_output_tokens` | parte de la salida que fue razonamiento | contenido en `output_tokens` | `reasoning_tokens` |
| `total_tokens` | `input_tokens + output_tokens` (4.288 de 4.288): **no** suma el razonamiento ni la caché aparte | — | no se guarda: se recalcula |

Cómo se deduplica y se llega a deltas:

- **La fuente es `token_usage_record`, deduplicado por `response_id`.** 4.270 records, 4.270 `response_id` distintos, ninguno compartido entre archivos. En un rollout nuevo sin `token_usage_record`, el respaldo es el delta de `total_token_usage` (`derived`).
- **Un `token_count` con `info: null` se ignora:** no es un evento ni un 0. No aparece en las 4.288+ muestras de esta instalación (todos traen `info`); la regla es defensiva y la fixture `cdx-0001` lo cubre.
- **`token_count` repite.** Hay 32 `token_count` con el mismo acumulado que el anterior (sin uso nuevo): un delta de cero que no se cuenta. Fuera de esos, en los 4.208 pasos el delta del acumulado es idéntico a `last_token_usage`, y el primero de cada rollout es igual a su `last_token_usage`. No se vio ningún reinicio (el acumulado nunca bajó); si aparece uno, el delta no es confiable y queda marcado, no se adivina.
- **El acumulado se queda corto cuando hay compactación.** Cuando Codex compacta el historial hace una llamada más (un ítem `compacted` y su `token_usage_record`), y esa llamada **entra en `thread_token_usage` del record pero no en `total_token_usage` del `token_count`**. En los 7 rollouts con `compacted` la suma de records supera al último acumulado (por ejemplo, 10.329.967 contra 10.082.814: la diferencia, 247.153, es exactamente la llamada de compactación). En los 41 rollouts sin compactación coinciden. Por eso la regla 9: el delta de `token_count` subcuenta justo las llamadas más caras.
- **Modelo por turno.** El `model` sale del `turn_context` cuyo `turn_id` es el del record (4.270 de 4.270 tienen su `turn_context` antes). 4 rollouts cambian de modelo a mitad; el modelo es del evento, no de la sesión.
- **Sesiones bifurcadas.** `session_meta` puede traer `forked_from_id`/`parent_thread_id` y un rollout puede tener dos `session_meta`. Con la identidad por `response_id` no se duplica nada aunque un fork repita historial; en esta instalación ningún `response_id` aparece en dos archivos.
- **Carpeta y proveedor:** `session_meta.cwd` y `model_provider`. `session_meta.source` (`cli`, `vscode`, `exec`, `subagent`) no se guarda en el MVP.

## Contrato del evento normalizado (`usage_events`)

Una fila por evento de proveedor. Desconocido es `null`, nunca 0.

| Campo | Contenido |
|---|---|
| `event_id` | `claude:<message.id>` · `codex:<response_id>` (clave primaria, decisión 8) |
| `occurred_at` | instante del evento, UTC ISO 8601 |
| `source` | de dónde se leyó: `claude-transcript` · `codex-rollout` · `stats-cache` |
| `provider` | `anthropic` · `openai` |
| `model` | id exacto del proveedor, o `null` |
| `harness` | `claude-code` · `codex` |
| `session_id` | `sessionId` / `session_id`; `null` en `backfill` |
| `project` | nombre de proyecto derivado de la carpeta de trabajo (el de `usage.project_name`), o `null` |
| `input_tokens` · `output_tokens` · `cache_read_tokens` · `cache_write_tokens` · `reasoning_tokens` | decisión 7 |
| `quality` | `reported` (el proveedor reportó el uso de ese evento) · `derived` (delta de un acumulado) · `backfill` (importado de la caché de `bk stats`: sin sesión, sin atribución) |
| `raw_ref` | dónde se leyó: ruta del archivo y offset de bytes; solo para auditar, no se vuelve a leer el contenido |

Qué es `null` por proveedor:

- `backfill` (caché de `bk stats`, que guarda `[día, modelo, proyecto, in, out, cw5, cw1h, cr]`): `session_id` y `raw_ref` son `null`, `reasoning_tokens` es `null` (la caché no lo separa) y `occurred_at` es el mediodía UTC del día que guarda la caché (que `bk stats` cortó en hora local): agrupada por día, puede correrse un día en el borde de la zona horaria.
- Claude: `reasoning_tokens` es `null` si la fila no trae `output_tokens_details`.
- Codex: `cache_write_tokens` vale lo reportado (0), no `null`, porque el campo viene siempre.

**Backfill y transcripts no se duplican:** la caché de `bk stats` guarda una fila por `message.id` (`msgs[id]`), así que un evento `backfill` de Claude tiene `event_id` = `claude:<message.id>`, el mismo que el del transcript; en los 30 días en que coinciden gana el `reported` (decisión 8) y no hay doble conteo.

**Decidido (`@lautioliver`, 2026-12-01): se agrega la columna `cache_write_1h_tokens`.** El precio de la caché de Claude distingue la escritura de 5 minutos de la de 1 hora, y el contrato pedido no tiene dónde guardarlo (`cache_write_tokens` es la suma). Para costear sin adivinar se suma una columna, `cache_write_1h_tokens` (parte de `cache_write_tokens`; `null` donde la fuente no la separa: el backfill de la caché de `bk stats` sí la trae, como `cw1h`). 

## Atribución

Cada evento se atribuye a una tarea (kit/ADR-005, `task.json`) y a un PR con un nivel, y el nivel se muestra siempre:

- **`direct`:** el evento lleva el `session_id` anotado por el hook de la tarea. **En el MVP no hay eventos `direct`**: `task.json` no guarda el `session_id` y anotarlo toca `task_events.py` (decisión 2).
- **`inferred`:** el evento no se ata a la tarea por id sino por evidencia: la carpeta de la sesión es el worktree de la tarea **y** el instante cae entre `created` y `closed` de la tarea, **o** la sesión empieza con `/implement-issue N` o `/review-pr N`, **o** su rama coincide con la del issue. En los tres casos el instante tiene que caer en esa ventana: lo posterior a `closed` queda `unattributed`, aunque la sesión siga abierta. **(Propuesta)** La ventana `created`–`closed` en las tres vías es del agente: la épica solo la pone junto al worktree, y `lib/metrics.py` hoy atribuye por el primer `/implement-issue N` o la rama, sin ventana de tiempo.
- **`unattributed`:** lo demás, y siempre el `backfill`.

Nunca se reparte consumo entre tareas para completar el 100%: lo que no se puede atribuir se muestra como no atribuido.

### Relación con los stores vecinos

- **Ruteo (ADR-002, `~/.local/state/bk/routing/`) y aprendizaje (kit/ADR-007, `task_end`):** Insights los **lee** para cruzar tarea, rol y resultado, y no los copia ni los escribe. El store de Insights guarda consumo; el resultado de una tarea sigue viviendo donde nació.
- **`task.json` y `events.jsonl` de kit/ADR-005:** solo lectura. Este ADR no enmienda kit/ADR-005.
- **Contexto:** retroalimentación, como el ruteo. No agrega una dependencia entre contextos (`docs/reference/contexts.md` no declara contextos todavía).

## Privacidad

Se guardan **solo metadatos**: contadores, identificadores, modelo, proyecto y tiempos. Nunca prompts, respuestas, argumentos de herramientas, contenido de archivos ni secretos. Los lectores no copian el texto de ninguna fila, y las fixtures (`tests/fixtures/insights/`) llevan `[omitido]` donde la fila real tiene contenido, con ids, rutas y valores inventados con la forma real. La ingesta es best-effort y **no corre en hooks**: si falla, no frena a ningún agente.

## Alternativas descartadas

- **Seguir con tres lectores y tres cachés.** Dan números distintos para lo mismo y ninguno conserva la historia de más de 60 días; los transcripts se borran a los 30.
- **Sumar los campos de Codex como los de Claude.** Cuenta la caché dos veces: `input_tokens` ya la incluye.
- **Usar `token_count` (acumulado) como fuente de Codex.** Es más simple, pero subcuenta las llamadas de compactación y obliga a manejar acumulados repetidos y reinicios. Queda como respaldo `derived`.
- **Deduplicar por archivo.** Las sesiones retomadas de Claude repiten mensajes en otro archivo.
- **JSONL o JSON como store.** Reingestar sin duplicar y consultar por período con 100k eventos pide índices y upserts; SQLite de la biblioteca estándar lo da sin dependencias.
- **Repartir el consumo no atribuido en proporción.** Inventa una precisión que no existe.

## Consecuencias

- Hay una sola definición de qué es cada campo de token, y un test de conciliación por proveedor puede probarla contra las fixtures.
- El store entra antes que la UI: así se deja de perder historia al día 30.
- Con atribución solo inferida, parte del consumo sale como `unattributed`; la cobertura se ve siempre. Mejorarla es el issue aparte de `session_id` (ruta sensible, con su propia aprobación).
- Los precios quedan afuera de las decisiones de este ADR: el costo es «≈ API» con precio fechado, nunca lo que se paga. Los resolvió #108: la tabla `model_prices` del store (`valid_from` por tarifa; sin tarifa, N/D y no 0) reemplazó a `usage.PRICES`; ver el README.
- **Sin verificar, a revisar cuando haya muestras:** que `cache_write_input_tokens` de Codex sea inclusivo o excluyente (siempre 0 hoy); que el acumulado de Codex no se reinicie (0 reinicios en 4.288 muestras); el comportamiento de otras versiones de Codex o Claude Code. El `bk insights doctor` tiene que informar si aparece un valor que contradice la matriz.
- Issues que siguen: el store y los adapters (con las fixtures de `tests/fixtures/insights/`), la atribución, `bk insights`, `bk tokens`/`bk stats` sobre el store y la pestaña del hub.

## Enmienda 2026-12-02

Decidida por @lautioliver en el chat de la sesión orquestadora (ronda extra sobre el PR #120, issue #106), y resuelve la **(Propuesta)** de la sección Atribución:

- La ventana `created`–`closed` de la tarea se exige **solo cuando se atribuye por la carpeta** (el worktree de la tarea).
- Las vías por **comando** (`/implement-issue N`, `/review-pr N`) y por **rama** atribuyen **sin mirar el horario**, como hoy `lib/metrics.py`: un fix tardío en la rama del issue sigue contando para ese PR. Si hay varias tareas del mismo número, la sesión queda `unattributed` (`ambiguous`).
- Sigue valiendo que el nivel de todo esto es `inferred`, y que una sesión sin evidencia queda `unattributed`.

El texto aceptado de arriba no se reescribe: donde dice que «en los tres casos el instante tiene que caer en esa ventana», rige esta enmienda.
