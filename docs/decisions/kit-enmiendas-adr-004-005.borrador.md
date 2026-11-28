# Borrador: enmiendas a ADR-004 y ADR-005 del kit (#41)

**Estado: borrador local, sin publicar.** No está en barrilete-kit ni en un PR, y no modifica ningún ADR aceptado. Fuente: ADR-003 de este repo tal como está en `main` (`0364135`, PR #55). Base del kit: `docs/decisions/kit/ADR-004-…` y `ADR-005-…` del kit en `main` (último cambio `3e8ba9f`), cuya versión `.es.md` es igual a la copia de `docs/decisions/kit/` de este repo.

Formato del kit: un ADR aceptado no se reescribe; se le agrega una sección `## Enmienda AAAA-MM-DD` (ver ADR-004 *Enmienda 2026-11-04*). El kit tiene cada ADR en inglés (`.md`) y en español (`.es.md`): este borrador está solo en español, y la versión en inglés se escribe cuando se decida publicarlo.

En cada punto, **[confirmado]** es una decisión de Lautaro registrada en ADR-003 (*Decisiones confirmadas en el chat*) y **[propuesto]** es texto de ADR-003 que sigue en estado *Propuesto* y que nadie aprobó por separado.

## Qué separa este borrador de su publicación

El kit tiene un solo dueño y colaborador, @lautioliver; `.github/team.json` del kit no tiene integrantes. Los ADR del kit se aceptaron con un comentario suyo en el PR del kit (ADR-004: lautioliver/barrilete-kit#237; ADR-005: en el chat, 2026-11-04). Por eso la pregunta abierta de ADR-003 («¿quién acepta y coordina las enmiendas?») se responde con un nombre, Lautaro, y quedan tres decisiones que solo él puede tomar, en este orden:

1. **¿Se propone ahora o después de aceptar ADR-003?** ADR-003 sigue *Propuesto* y su contrato de lease no tiene adaptador registrado (#38–#40). Llevar al kit un contrato que todavía puede cambiar obliga a una segunda enmienda. Si se espera, este borrador queda en la rama local hasta entonces.
2. **¿Alcance: solo con el supervisor habilitado, o siempre?** Este borrador limita cada cambio a los proyectos que usan el supervisor de `bk`, y deja igual el comportamiento de un proyecto sin `bk` o sin supervisor (ADR-004 D2: sin `bk`, todo es `sub`). Si la regla «ningún implementador como subagente» tiene que valer siempre, cambian D1, D2 y D5 para todos los proyectos del kit.
3. **¿Dónde viven los hooks de marca de sesión?** ADR-005 D1 dice que el kit trae los hooks que escriben eventos y el orquestador los implementa; ADR-003 dice que los hooks de marca «se implementan en cada adaptador». Si los trae el kit, es otro hook registrado en `.claude/settings.json` (y `.codex/hooks.json`, `.agents/hooks.json` de Agy), y ADR-005 lo tiene que nombrar; si los trae `bk`, el kit solo documenta las variables de entorno.

Con esas tres respuestas, publicar es: abrir un issue en barrilete-kit (skill `create-issue`), un PR con las dos secciones `## Enmienda` en `.md` y `.es.md`, y la aceptación es un comentario de Lautaro en ese PR que confirme cada punto, como en #237. Su respuesta (aceptada, cambios pedidos o rechazada) se registra en ADR-003, que es el segundo criterio de #41. Ningún agente abre ese issue ni ese PR sin su «sí».

---

## Enmienda propuesta a ADR-004

```markdown
## Enmienda AAAA-MM-DD

Por lautioliver/barrilete-workspace ADR-003 (supervisión local y leases), decidido por @lautioliver en el chat en los puntos que lo indican. Vale solo cuando el supervisor de `bk` está habilitado; sin él, D1 a D5 y las enmiendas anteriores siguen igual. El texto aceptado de arriba no se reescribe.

- **Actores (D1).** Además del orquestador, puede haber un supervisor (Codex por defecto) y orquestadores de proveedor en paralelo (por ejemplo Claude y Agy). El supervisor propone el plan, arbitra y pausa; no implementa, no aprueba en nombre de la persona, no mergea ni publica. La persona aprueba el plan completo antes del primer lanzamiento. Ningún orquestador recibe un issue que ya tiene otro. [propuesto]
- **Todo implementador es un agente `bk` con su lease (D1, D2 y el límite de Consecuencias).** `implementer` e `implementer-light`, de cualquier proveedor, Agy incluido, se lanzan como proceso propio de `bk`, nunca como subagente, aunque `roles.yml` diga `sub`. El límite «`implementer-light` siempre `sub`» se levanta: `bk run` lo lanza con su definición, su modelo y su lease (lautioliver/barrilete-workspace#42). `reviewer` y los subagentes que no implementan siguen como `sub` y no tienen lease. Habilitar subagentes implementadores requiere otro ADR. [confirmado 2026-11-28]
- **Rama base (Consecuencias).** Un issue cuya base de PR no es la rama por defecto no se lanza: queda en «No lanzados» del mensaje final y se le avisa a la persona (antes se lanzaba como `sub`). [confirmado 2026-11-28]
- **D4 cambia.** La persona contesta con `bk say` o `bk approve` desde una terminal humana separada, fuera del chat y del árbol de procesos de cualquier agente. El flujo `! bk say` dentro del chat del orquestador deja de usarse. El hook de barandas los niega en las herramientas de un agente, y `bk` rechaza una llamada desde una tarea (`BK_TASK_DIR`) o desde el árbol de procesos de un harness. El orquestador sigue mostrando la pregunta; nunca la contesta. [confirmado 2026-11-27]
- **D5 cambia.** El tope de 3 implementadores activos es global por máquina, para todos los orquestadores y proveedores juntos, relanzamientos incluidos; lo hace cumplir la reserva del supervisor (issue y slot juntos, bajo un lock), no la cuenta de cada orquestador. Un orquestador no ocupa slot. Hay como máximo una review activa por PR, fuera de esos slots. Un hotfix espera un slot en una cola prioritaria, sin interrumpir a nadie. [confirmado: tres implementadores y una review por PR; propuesto: la cola de hotfix y que el orquestador no ocupe slot]
```

## Enmienda propuesta a ADR-005

```markdown
## Enmienda AAAA-MM-DD

Por lautioliver/barrilete-workspace ADR-003, decidido por @lautioliver en el chat en los puntos que lo indican. Vale solo cuando el supervisor de `bk` está habilitado. El texto aceptado de arriba no se reescribe.

- **La tarea suma la ejecución y el lease (D2).** `task.json` de un implementador agrega `run_id`, `lease_id`, `provider`, `harness`, `model` (los realmente usados, o `unknown` si el adaptador no los puede comprobar; nunca inventados), `worktree` y `last_heartbeat_at`. Un subagente que no implementa solo lleva atribución (`provider`, `harness`, `model`), sin lease. [propuesto]
- **La reserva va antes que la tarea (D2, D6).** El issue y el slot se reservan al aprobar el plan, antes de crear o lanzar la tarea; sin los dos juntos, la tarea no se crea. `pending` sigue siendo un estado de la tarea, no una prueba de aprobación humana. [propuesto]
- **Entorno del agente (D1).** Además de `BK_TASK_DIR`, el orquestador pasa `BK_RUN_ID` y `BK_LEASE_ID`. El hook de inicio de sesión de cada harness los valida y los copia en una marca de sesión (`${XDG_STATE_HOME:-~/.local/state}/bk/supervisor/sessions/<harness>-<session_id>.json`); con eso el supervisor enlaza el lease con la sesión principal. Sin una marca atribuible a esa sesión, el lease queda `reserved`, conserva issue y slot, y pide intervención humana. Sin las variables, los hooks no escriben marca y salen con 0, como hoy. [confirmado 2026-11-28]
- **`bk done` cierra la tarea, no el lease (D4).** El cierre declarado deja la tarea en su estado terminal como hasta ahora, pero no libera el slot: el lease pasa a `completed` o `released` solo cuando el adaptador comprueba que el proceso (PID y hora de inicio) y la sesión del harness ya no están. Un harness sin evento de fin (Agy) libera solo cuando el proceso termina. [propuesto]
- **Eventos (D5).** Los hitos del lease (`lease_started`, `lease_stale`, `lease_recovered`, `lease_completed`, `lease_released`) van al bus local del supervisor, con códigos cerrados y sin texto, no al `events.jsonl` de la tarea. Los heartbeats actualizan estado y no agregan eventos. [propuesto; valores confirmados 2026-11-27]
- **Pregunta abierta de Codex.** Sigue abierta: sus hooks corren solo con la ruta y el hash aprobados en `~/.codex/config.toml`, y no se vio el payload de sesión ni el PID de un hook. Codex no recibe adaptador hasta verificarlo (lautioliver/barrilete-workspace#37, #40).
```

---

## Recorrido con Agy (para el PR del kit, como ejemplo)

Lo que pasa hoy, con el contrato de ADR-003 en `main`, cuando el plan asigna un issue a un implementador de Agy:

1. La persona aprueba el plan en su terminal. El supervisor reserva issue y slot juntos; el lease queda `reserved`.
2. `bk run` lanza `agy` como proceso propio con `BK_TASK_DIR`, `BK_RUN_ID` y `BK_LEASE_ID`. Nunca como subagente de una sesión Neon.
3. El `SessionStart` de Agy (en `.agents/hooks.json`) escribe la marca `agy-<conversationId>.json` con el PID del proceso `agy` (el `PPID` del hook) y su hora de inicio. `modelName` da el modelo.
4. **Hoy el lease no pasa a `running`.** Un subagente de Agy dispara su propio `SessionStart` en el mismo proceso, con el mismo entorno y sin el id del padre, así que el adaptador no puede atribuir la marca a la sesión principal. El lease queda `reserved`, con issue y slot, y aparece en `needs_human`. Destrabarlo es #38: un campo o evento verificado que distinga la sesión principal, con una prueba en la que la marca de un hijo no se enlace.
5. Con ese criterio verificado: el lease pasa a `running`, el heartbeat lo renueva cada 60 s y a los 5 min sin señal pasa a `stale` sin liberar.
6. El agente abre el PR y cierra la tarea con `bk done pr <n>`. Agy no tiene evento de fin de sesión: el lease se completa recién cuando el proceso `agy` ya no está. Un `agy` interactivo que sigue abierto conserva el slot.
7. Las preguntas del agente se contestan con `bk say` desde la terminal humana; el hook de barandas de Agy tiene que negarlo dentro de la sesión (cómo niega un hook de Agy sigue sin verificar, ver #37).
8. Los subagentes de una sesión Agy no se pueden reconocer como implementadores (`Role` y `TypeName` son texto libre): que no implementen descansa en las instrucciones. Es un riesgo aceptado o no por Lautaro (pregunta abierta de ADR-003), y conviene decirlo en el PR del kit.
