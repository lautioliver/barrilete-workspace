> [!WARNING]
> **Deprecado.** Este repo está archivado y ya no se mantiene: el trabajo de barrilete pasa a [Orca](https://github.com/stablyai/orca) y a [barrilete-kit](https://github.com/lautioliver/barrilete-kit). Los issues que siguen vivos se movieron a barrilete-kit.

# barrilete-workspace

Workspace personal de agentes sobre [Barrilete Kit](https://github.com/lautioliver/barrilete-kit), manejado desde la terminal.
Los agentes y los chats corren en la app Orca; `bk ls` y `bk monitor` muestran su estado (rol, modelo, issue) y `bk checkpoints`, lo que te espera.

```
bk                 (el workspace del proyecto en Orca)   bk s   (sesiones)
bk plan "<idea>"   bk run <issue>   bk review <pr>   bk fix <pr> "…"   bk orchestrate
bk ls              bk go <agente>   bk stop <agente>   bk clean [--yes]  bk sueltos
bk peek [agente]   bk say <agente> "…"   bk watch <agente>
bk chat            bk new           bk name "…"      bk handoff [chat]   bk revive
bk monitor         bk checkpoints   bk tasks         bk done <resultado>   bk approve <tarea>
bk account         bk account use <cuenta> [--global]  bk run … --account <cuenta>
bk roles           bk mode <rol>    bk profile [perfil]  bk song [estación]   bk theme [day|night|auto]
bk ask [tarea "…"] bk models [provider]
```

## Workspace (`bk`)
Uno por proyecto: `bk` en la carpeta de un proyecto muestra su workspace en Orca, y `bk open <proyecto|ruta>`, el de otro.
Los chats y los agentes son terminales de Orca (ver *Orca*, abajo).

- **Chat**: un `claude` (o `codex`, `agy`, `cursor`) donde hablás con los agentes. Para responderles, usá `bk say` desde una
  terminal humana separada: dentro del chat (`! bk say …`) se niega.
- **Un solo estilo**: los colores de las vistas de terminal salen de la paleta de `lib/gentle.py` (día y noche, la que
  cambia `bk theme`) y el glifo, el texto y el color de cada estado, de `gentle.STATES`: `●` trabajando · `◐` en 2º plano ·
  `!` te espera o pide permiso · `?` te pregunta · `⚠` ¿trabado? · `✓` listo · `○` libre. `bk ls`, `bk s`, el monitor y los
  selectores dicen lo mismo.
- **Contexto de cada sesión**: cada llamada vuelve a leer todo el contexto, así que una sesión larga sale cara.
  `bk monitor` lo muestra en la columna CTX (rojo desde el umbral, 200k por defecto; ámbar desde 3/4 del umbral), y
  `bk land` sugiere `/clear` o un chat nuevo si el chat que lo corrió pasa el ámbar. Sale del último turno del transcript
  (`usage.context_of`), sin llamar a ningún modelo.
  Al agente se lo dice un hook de Claude Code (`lib/context_hook.py`, en `UserPromptSubmit` y `PostToolUse`): un mensaje
  en su contexto al cruzar el ámbar (recomendar `/clear` o un chat nuevo con su resumen, `bk handoff`), al cruzar el umbral (cerrar en un punto estable y dejar
  el resumen para seguir, abajo; un agente de bk termina con su `bk done`) y después cada +100k. No repite (estado en `~/.cache/bk/context_hook/`),
  no corre en subagentes y ante cualquier error no dice nada. Se instala en `~/.claude/settings.json`, en `hooks`:
  `{"type": "command", "command": "python3 ~/barrilete-workspace/lib/context_hook.py", "timeout": 5}` en
  `UserPromptSubmit` y en `PostToolUse` (con `"matcher": "*"`).
  **El umbral lo elegís vos**: `bk context 300k` lo
  guarda en `~/.config/bk/context` para todos los chats; `bk context default` vuelve a 200k, la ventana estándar de
  contexto de Claude. El ámbar va en 3/4 del umbral.
- **Seguir en un chat nuevo (handoff)**: el resumen tiene siempre el mismo formato (`lib/handoff.py`): de dónde viene
  (sesión, chat, rama, cuenta: lo completa bk, no el agente), hecho, falta (empezando por el primer paso),
  te espera a vos, no tocar y archivos y comandos; como mucho 40 líneas. Queda en
  `~/.local/state/bk/handoffs/<session_id>.md`. Lo pide el aviso rojo, o vos: `bk handoff [chat]` se lo pide a ese chat
  (desde Claude, `! bk handoff` imprime el pedido; desde Codex, corré `bk handoff` en su terminal) y
  `bk handoff --term <terminal>`, al de esa terminal de Orca. `bk chat --desde <chat|sesión>` (o «Seguir desde» en
  `bk new`) abre un chat nuevo en la misma carpeta, con la misma cuenta y el mismo proveedor, con el resumen como primer
  mensaje (va como argumento del proveedor, nadie lo escribe en la terminal) y lo borra. `bk handoff --listos`: los que hay;
  `bk s` marca con `↪` las sesiones que dejaron uno.
  **El chat nuevo se abre solo**: cuando Claude guarda el resumen, su hook (`lib/context_hook.py`, en el Write de
  ese archivo) corre `bk handoff --listo <sesión>`; Codex hace lo mismo al terminar el turno que lo guardó (`Stop`,
  `hooks/codex_handoff.py`). Si lo pediste vos con `bk handoff`, bk abre el chat nuevo en el
  momento (`bk chat --desde`); si lo pidió el aviso rojo, no abre nada solo: queda listo y `bk handoff --seguir` abre el
  más nuevo. Una sola vez por pedido, aunque el agente guarde el archivo de nuevo. El `.json` anota quién lo pidió (`via`).
  Con `--cerrar`, el chat viejo se cierra cuando el nuevo abre: bk anota la terminal en `<session_id>.cerrar`, junto al
  resumen, y `bk handoff --listo` la cierra solo si sigue siendo la de esa sesión y la marca tiene menos de media hora. Un
  pedido sin `--cerrar` borra la marca de uno anterior.
- **El handoff con Codex**: Codex registra su sesión con `hooks/codex_handoff.py`, que tiene que estar en
  `~/.codex/hooks.json` (`.codex/hooks.json` del repo solo aplica dentro del repo). `bk codex install` lo registra en el
  `hooks.json` del `CODEX_HOME` elegido: agrega los ocho eventos del hook (`SessionStart`, `UserPromptSubmit`,
  `PreToolUse`, `PostToolUse`, `PermissionRequest`, `Interrupt`, `SessionEnd`, `Stop`) y conserva lo que ya estaba en el
  archivo; si el archivo no es un JSON con la forma esperada, no lo toca. Sin ese registro, `bk handoff` sobre un chat de
  Codex dice que falta el hook y no pide el resumen.
  bk abre Codex con `--no-daemon` (los chats y los agentes): desde la 0.172, Codex corre los hooks dentro de su daemon
  compartido (`codex app-server --managed-daemon`), con el entorno de la terminal desde la que arrancó el daemon, y el hook
  anotaría esa terminal y no la del chat (#85). Con `--no-daemon`, el servidor de Codex corre dentro del proceso del chat.
  A los chats (no a los agentes de `bk run`) bk también les pasa `--add-dir <carpeta de resúmenes>`
  (`~/.local/state/bk/handoffs`, la de `lib/handoff.py dir`): el resumen se guarda ahí, fuera del sandbox de Codex, y sin la
  opción Codex frenaba a pedir permiso (#90). Es la única carpeta de más donde puede escribir, y se suma a la del proyecto
  (según su `--help`): sirve cuando Codex puede escribir en el proyecto (sandbox `workspace-write`); con el de solo lectura,
  Codex va a seguir pidiendo permiso. Con espacios o caracteres de shell en la ruta no se pasa: bk lo avisa y Codex pide
  permiso. Un Codex anterior que no ofrece una opción en su `--help` se abre sin ella, como antes. Un `codex` abierto a
  mano, fuera de bk, sigue usando el daemon: `bk handoff` no encuentra su sesión.
- **Limpieza de ramas** (`lib/branches.py`, a mano: ningún comando de `bk` la corre sola): `python3 lib/branches.py sweep
  [--dry-run]` borra, en todos los proyectos de `bk new`, las ramas terminadas (su PR está mergeado y la rama apunta al
  mismo commit, o la entró `bk land`) con su worktree y, si apunta al mismo commit, la de GitHub. Nunca toca la rama
  principal, una con un PR abierto (aunque ya haya entrado con `bk land`: GitHub cerraría el PR), una con commits que no
  entraron, un worktree con algo sin commitear (ni archivos nuevos) ni uno donde trabaja un proceso (si `lsof` falla,
  ningún worktree). Una recién creada, sin commits, tampoco: puede ser trabajo que empieza; `branches.py rm <repo> <rama>`
  sí la borra. `branches.py list` las muestra en JSON. Si no se pudo consultar el estado de los PRs (sin red, `gh` falla),
  la rama de GitHub no se borra. En GitHub, los repos de barrilete además borran la rama de un PR al mergearlo
  («Automatically delete head branches»).

## Orca
Los agentes y los chats viven en la app Orca (épica #149). Todo pasa por la CLI de Orca (`orca`, `lib/orca.sh`); `BK_ORCA`
apunta a otra, que es lo que usan los tests.

- **Cada agente, una terminal de Orca en su worktree**: `bk run N` abre una terminal titulada `iN` en el workspace
  del worktree del issue (`orca terminal create --worktree path:<worktree>`), con el comando, el rol, el modelo, la
  cuenta y las variables de siempre. Si Orca no conoce ese worktree, la abre en el workspace del proyecto con `cd` al
  worktree. Después vincula el workspace al issue y lo cuelga del principal (`orca worktree set --issue N
  --parent-worktree …`; `bk fix` lo vincula al issue de la rama del PR, nunca al número del PR): así se ve en la
  barra de Orca y el panel Épicas lo reconoce. La shell queda abierta cuando el agente termina, y la terminal sigue
  aunque se cierre la de quien lo lanzó (`--keep-open`).
  Orca puede tener ocultos los worktrees que no creó (es una preferencia de cada proyecto): ahí el agente corre igual,
  pero no sale en la barra ni en el panel. bk avisa al lanzar y da el comando para mostrarlos
  (`orca repo set --repo path:<proyecto> --external-worktree-visibility show`); no la cambia.
- **El registro de bk**: Orca no deja etiquetar terminales, así que bk anota las suyas en
  `~/.cache/bk/orca/terminals.json` (`{"<handle>": {kind, win, project, role, ref, account, dir, wt, ts}}`, con
  candado; `wt` es el workspace donde Orca la abrió). Una entrada cuenta solo si Orca tiene viva esa terminal en ese
  mismo workspace, y al lanzar se sacan las que Orca ya cerró. Si Orca no responde, bk lo dice, no lanza ni saca a
  nadie del registro. El «pane» de bk es el handle de la terminal
  (`term_…`): el hook de estado lo toma de `ORCA_TERMINAL_HANDLE`, así la sesión real reemplaza al pre-registro.
- **`bk ls`** lista los agentes del registro que siguen vivos en Orca, con su estado (`working`, `waiting`, `done`…: el hook
  `hooks/agent_state.sh` anota la sesión con el handle de la terminal, `ORCA_TERMINAL_HANDLE`, como pane; `-` si todavía no
  hay sesión). `lib/agents.py` (`waiting`, `resolve`, `state`, el selector) lee el mismo registro y la pantalla de cada
  terminal (`orca terminal read --screen`, con las filas cortadas al ancho de la terminal unidas); consulta a Orca una vez por consulta y `bk monitor`, en cada refresco; con Orca sin responder no lista ninguno. **`bk go <agente>`** muestra su terminal
  (`orca terminal focus`), por su nombre o por una parte del nombre si es el único; **`bk stop <agente>`** cierra
  su terminal, cancela su tarea y limpia su estado. `bk stop` nunca cierra una terminal que no está en el registro.
- **Hablar con un agente** (`tests/test_orca_hablar.sh`): **`bk say <agente> "…"`** le escribe a su terminal
  (`orca terminal send --text … --enter`) después de la confirmación de una persona, como siempre. Si el agente está
  trabajando (su estado, `working`, sale del hook), el mensaje se encola en su tarea y el hook lo escribe al terminar el turno
  (`bk say --now` lo escribe ya). Con un menú abierto en su pantalla, solo pasa un número; si la pantalla no se puede leer (Orca no responde, o devuelve algo inesperado), no escribe nada y lo dice (lo encolado sigue en la cola; `bk handoff` y `bk bitacora` tampoco escriben). Sin agentes dice `sin agentes en Orca`. **`bk peek [agente] [n]`**
  muestra su pantalla (`orca terminal read --screen`, con las filas cortadas al ancho unidas, así un pie de menú partido se reconoce; solo lo que se ve: `n` no trae historia; sin agente, un resumen de cada uno), y **`bk watch <agente>`** muestra
  su terminal en Orca, como `bk go`. **`bk review <pr>`** y
  **`bk fix <pr> "…"`** lanzan el reviewer (`pr<n>`) y el implementer (`f<n>`, en el worktree de la rama del PR) como
  cualquier agente de Orca, y se les habla igual.
- **`bk`** muestra el workspace del proyecto de esta carpeta en Orca y **`bk open <proyecto|ruta>`**, el de ese proyecto
  (`orca worktree activate`); `bk open` sin argumento lista los workspaces de Orca.
- **Los chats** (`kind: chat` en el registro): **`bk chat`** abre un chat en una terminal nueva del workspace principal
  del proyecto, titulada con el nombre del proyecto (`proj`, y `proj-2`, `proj-3`… si ya hay otro); lleva
  `BK_PROJECT`, la cuenta y el proveedor de siempre, y el registro anota el proveedor. `--nombre X` le pone ese
  nombre a la pestaña; `--suelto` lo abre en `~/.bk/chats` (con `cd`, en el workspace del proyecto de acá, o en el
  de este chat si ya es un chat suelto; fuera de un proyecto de Orca, en cualquier workspace que Orca conozca);
  `--rama X` y `--carpeta D` lo abren en el workspace de esa carpeta (`<proyecto>-<rama>`), y si ya hay un chat en
  esa carpeta (se busca por la carpeta del registro, no por el nombre) lo muestran. `bk chat` pregunta el
  proveedor (`agy`, `codex`, `cc` o `cursor`); `--proveedor P` o `BK_CHAT_PROVIDER=P` lo elige sin preguntar (un nombre que
  no está en la lista falla) y sin terminal, donde no hay menú, abre Claude. Si Orca no responde, no abre otro: podría quedar duplicado. Los chats no los listan `bk ls` ni `bk go`
  (son de los agentes): se llega a ellos por su pestaña de Orca, y `bk handoff <nombre>` los encuentra por su nombre.
  **`bk name "<nombre>"`** (desde un chat) renombra la terminal (`orca terminal rename`) y lo anota en el registro;
  sin nombre lo muestra, y `bk name -` vuelve al título automático. **`bk handoff [chat]`** pide el resumen al chat
  (por su nombre o el de esta terminal); cuando lo escribe, **`bk chat --desde <chat|sesión>`** abre el chat nuevo
  con el resumen como primer mensaje y, con `bk handoff --cerrar`, cierra el viejo (se
  abre solo si lo pidió la persona). El chat nuevo de un chat suelto se abre en el
  workspace donde estaba el viejo. Si la terminal nueva ya tomó el resumen y falla el registro, queda abierta y
  bk avisa: no la cierres, tiene el único ejemplar.
- **Las cuentas** (`bk account`): la cuenta va con el **espacio del proyecto** de acá (`bk account use <cuenta>` la anota en
  `~/.local/state/bk/accounts/.espacios.json`; `bk account` dice cuál usa), y lo que lances desde ahí (agentes, chats)
  corre con ella: el registro de bk anota la cuenta de cada terminal. `--global` vale para toda la máquina y deja a cada
  espacio sin la suya de esa IA. `--relaunch` no hace nada: bk no relanza chats, así que el abierto sigue con la
  anterior hasta que abras uno nuevo (`bk chat`, o seguir con `bk handoff`). El relanzado queda para #176.
- **`bk term [carpeta]`** (la terminal rápida) abre una terminal de Orca titulada `term` en el workspace de esa
  carpeta (sin comando: la shell de siempre) y la anota en el registro (`kind: term`); si ya hay una viva para esa carpeta
  la muestra en vez de abrir otra.
- **El renovador del bot** (`ghapp.py keep`) se lanza suelto de la terminal con `nohup`.
- **`bk _notice <título> [texto]`** imprime el aviso en la terminal: Orca no tiene avisos propios (con Orca el chat nuevo se
  abre solo).


## Sesiones (`bk s`)
Selector de sesiones (`lib/sessions.py`): arriba las abiertas (Enter muestra su terminal en Orca), abajo las recientes de
todas las carpetas (Enter las retoma con `claude --resume` en un chat más de su proyecto, en su carpeta). `/` busca y `r`
recarga. Una sesión abierta fuera de Orca aparece como `afuera` y no se duplica. Para cerrar un agente, `bk stop`; un chat se
cierra en su pestaña de Orca y la conversación queda en recientes.

Una sesión cuya terminal se cerró sin que Claude avisara no figura como abierta: pasa a recientes y queda anotada en
`~/.cache/bk/dead.json` con el motivo. `bk revive` las lista y las retoma todas juntas, cada una como Enter sobre una
reciente (un chat más de su proyecto); `bk revive <id>…` solo esas (alcanza el principio del id),
`bk revive --forget [<id>…]` las saca de la lista sin retomarlas y `bk --dry-run revive` solo las muestra. Una
anotada sale sola de la lista si vuelve a abrirse o a los 7 días. Un cierre tuyo de la pestaña se ve igual que una
caída, así que la lista puede traer chats que cerraste a propósito: para eso están los ids y `--forget`.

## Hablar con los agentes sin entrar
- `bk peek [agente]`: la pantalla de un agente (sin agente: las últimas líneas de todos).
- `bk say <agente> "…"`: escribe en su terminal como si fuera tu teclado; sirve para responder un menú o aprobar un plan.
  Corré `bk say` desde una terminal humana separada, fuera del chat o la sesión del agente. Los guardrails bloquean el
  comando dentro de herramientas de agentes y el CLI verifica el proceso que lo invoca.
  Desde #57, `bk say`, `bk approve` y `bk supervisor approve|cancel` piden además la confirmación de una persona con
  Touch ID o la contraseña del sistema (macOS LocalAuthentication), antes de ejecutar nada. Si cancelás, el mecanismo
  no está disponible o hay error, la operación se deniega. No hay alternativa por terminal. El diálogo muestra solo la
  operación y el destino (el agente, la tarea o el run), nunca el texto del mensaje.
- `bk watch <agente>`: muestra su terminal en Orca (lo mismo que `bk go`).
- `bk fix <pr> "instrucción"`: implementer sobre la rama de un PR abierto. Lo lanza en el worktree que devuelve `prepare.sh --worktree` para el issue de la rama (`claude/<n>-…`): el de la épica `<repo>-wt/<N>` o `<repo>-wt/develop`, el mismo modelo que `bk run` (el ADR del kit sobre worktrees, barrilete-kit#375); ya no crea `<repo>-wt/pr<n>`. Si ese worktree lo tiene otro agente vivo, no lanza y dice quién. Si `prepare.sh` no acepta el issue (cerrado, bloqueado, de otra persona) o la rama no es de un issue (`claude/<n>-…`, `claude/hotfix/<n>-…`), solo se retoma si la rama ya tiene un worktree. Si `prepare.sh` deja el worktree en otra rama que la del PR (el issue tiene un segundo PR), no lanza. Necesita el kit con el modelo de worktrees (barrilete-kit#376): con un `prepare.sh` anterior, `bk` sigue usando la ruta que éste informa.

- `bk run` reusa el kit: `routing.py` elige el rol y `prepare.sh --worktree` asigna el issue y devuelve el worktree (el ADR del kit sobre worktrees, barrilete-kit#375: `<repo>-wt/develop` para un issue suelto o un hotfix, `<repo>-wt/<N>` para un sub-issue de la épica #N). bk lanza al agente ahí y no calcula la ruta. Con `develop/` o `<N>/` en manos de otro agente vivo (o con cambios sin commitear), `prepare.sh` sale con 75 y `bk run` no lanza: dice quién lo tiene. Lo propio de una sesión en este repo no cambia: worktree propio y `bk land --wait`.
- `roles.yml` dice qué provider/modelo corre cada rol; un proyecto lo pisa con `.barrilete/roles.yml`.
  El modo (`bk` o `sub`) también sale de ahí, pero `/orchestrate` lanza como agente `bk` solo al `implementer`:
  `reviewer` e `implementer-light` corren siempre como `sub` (kit/ADR-004).
- Perfiles de modelos (`bk profile`, `profiles.yml`): un juego de provider/modelo por rol (`normal`, `barato`, `a-fondo`, `codex`)
  que se cambia de una vez y vale para todos los proyectos. `bk profile barato` lo elige y `bk profile off` vuelve a
  `roles.yml`; `bk profile set <perfil> <rol> <provider>/<modelo>` edita uno (un perfil puede mezclar `claude/…` y
  `codex/…`). Editar copia los de fábrica a `~/.config/bk/profiles.yml`, que desde ahí manda.
  Solo cambia modelos: el modo sale de `roles.yml`. Orden: `.barrilete/roles.yml` del proyecto, el perfil y `roles.yml`.
  Los agentes que ya corren siguen con el modelo con el que arrancaron.
- Tareas (`bk ask`, `tareas.yml`): un modelo de cualquier proveedor (claude, codex, gemini) para un trabajo puntual,
  con una descripción que lee el orquestador para saber cuándo usarla. De fábrica: `imagenes` → `codex/gpt-6.1-sol`
  y `investigar` → `codex/gpt-6.1-sol` (codex corre con `--search`: búsqueda web). Antes era Gemini, pero su CLI
  busca siempre con `gemini-3.5-flash`, sea cual sea el modelo, y con la cuota gratis da 429. `bk ask imagenes "…"` corre sin pantalla en
  `~/.cache/bk/ask/<fecha>-<tarea>/` (codex escribe solo ahí; gemini sin `--yolo`; claude solo texto), imprime la
  respuesta y los archivos que dejó, y corta a los 10 min (`--timeout`); si el proveedor se quedó sin cuota (429) lo
  dice. `bk ask set <tarea> <provider>/<modelo> <para qué>` y `bk ask rm` las editan (en `~/.config/bk/tareas.yml`).
  Gemini es solo para tareas: no puede ocupar un rol (no tiene las barandas de Claude Code).
- `bk models [provider]`: los modelos para elegir. Codex sale de su CLI (`codex debug models`, guardado un día);
  Claude Code y Gemini no listan los suyos, así que salen de `models.yml` más `~/.config/bk/models.yml`.
  `bk models --providers` dice qué proveedores tienen sesión iniciada: claude y codex según sus cuentas (`bk account`), gemini si tiene clave
  (variable de entorno, `~/.gemini/oauth_creds.json` o el llavero; solo se mira que exista).
- `--dry-run` en cualquier comando de agentes, y en `bk chat` (también `--rama`, `--suelto` y `--desde`), muestra qué haría sin lanzar ni abrir nada. Lo mismo `bk --dry-run stop <agente>` (dice qué cerraría y qué tarea cancelaría) y `bk --dry-run clean --yes` (solo muestra).
- Perfiles de Codex (`codex/`, `bk codex`): `bk codex install` copia a `~/.codex` tres perfiles que gastan menos tokens
  (`bk-orquestador`, `bk-implementador`, `bk-liviano`; las cuentas de `bk account` los ven por symlink) y `bk codex`
  dice si están al día. Un agente `codex` arranca con el de su rol (`codex --no-daemon -p bk-implementador -m <modelo>`: el modelo
  sigue saliendo del perfil de bk); sin el archivo instalado, sin `-p`. Apagan plugins, apps, navegador, computer use e
  imágenes, que se mandan en cada llamada: el contexto de un turno baja de 21,9k a 14,9k–18,6k tokens (medido con
  Codex 0.170; detalle en `codex/README.md`). `bk ask` no los usa (`imagenes` necesita generar imágenes). El perfil de
  bk `codex` pone el implementer en `codex/gpt-6.2-sol` y deja el resto en Claude.
- Provider `codex`: los perfiles se probaron con `codex exec`; lanzar un agente `codex` desde bk, todavía no. Las barandas y los eventos de las tareas le llegan por el `.codex/hooks.json`
  del proyecto (los trae el kit), pero no está verificado que Codex los dispare igual que Claude Code.

- `bk song` reproduce radios de techno/house en segundo plano con mpv (`bk song help`); un género que no está en la lista se busca en radio-browser.info.
  `bk song ui` abre una pantalla en vivo con el gráfico del sonido (niveles reales de cada canal) y control con teclas; al salir, la música sigue.

Instalación: `ln -sf ~/barrilete-workspace/bin/bk ~/.local/bin/bk` y `brew install mpv`; los agentes necesitan la app Orca con su CLI (`orca`) en el PATH.

## Tareas (ADR-005 del kit)
Cada agente de `bk run`, `bk review` o `bk fix` trabaja sobre una tarea (`<issue>-<rol>`, `pr<n>-<rol>`) con estado y
eventos, en `~/.local/state/bk/tasks/<proyecto>/<id>/` (`task.json` y `events.jsonl`); el agente recibe la carpeta en
`BK_TASK_DIR` y los hooks del kit anotan inicio, espera, commits y PRs.
- Un segundo `bk run` sobre el mismo issue no lanza otro agente (con cualquiera de los dos implementers).
- `bk run` suelta el candado del worktree (`agent-lock` del kit) que tomó `prepare.sh` antes de lanzar al agente: el
  agente lo toma como su primer paso y `bk done` lo suelta. Si el candado es de otro agente vivo, `bk run` y `bk fix` no lanzan.
- El agente cierra con `bk done pr <n>` (o `blockers`, `dropped "…"`, `escalate "…"`); si termina sin cerrarla queda
  `incomplete`, y `bk stop` la deja `cancelled`.
- Su PR propone `pr<n>-reviewer`, que arranca con `bk approve` desde una terminal humana separada. Con `--orchestrated` (lo usa `/orchestrate`) no hay
  propuesta: el orquestador lanza al reviewer.
- `bk say` a un agente que trabaja se encola hasta que termine el turno (`--now` para ya).
- `bk tasks` las lista con su carpeta; `bk tasks prune --yes` borra las terminadas (nada se borra solo).

## Descartables de los agentes (`bk sueltos`)
Lo que un agente crea para tirar (carpetas de `mktemp`, borradores de un test) cae en un solo lugar y `bk` avisa de lo que
quedó fuera de lugar. Solo avisa: no hay hook que bloquee escrituras, y nada se borra ni se mueve solo.
- **La carpeta**: `~/.cache/bk/tmp/` (`BK_TMP_ROOT` la cambia). Cada agente que lanza `bk` (`bk run`, `review`, `fix`,
  `orch`, `plan`) arranca con `TMPDIR=~/.cache/bk/tmp/<ventana>-<azar>/`, una subcarpeta propia de su sesión (modo 700),
  así que `mktemp -d "${TMPDIR:-/tmp}/x-XXXXXX"` crea ahí y no en `/tmp`. Los chats (`bk chat`) y el lanzamiento supervisado
  (`bk supervisor`) todavía no la usan.
- **Largo de ruta**: un socket de Unix no pasa de 104 bytes de ruta en macOS. Si la subcarpeta no deja 30 bytes para el
  nombre del socket, `bk` no cambia `TMPDIR`, lo dice y el agente sigue con el del sistema.
- **`bk sueltos [--dias N] [--codex]`** lista, del proyecto donde corrés, según el modelo de worktrees por épica
  (ADR-008 del kit): en `<repo>-wt/` solo valen `develop/`, `<N>/` y `<N>-test/` (también `<n>-<desc>/`) de un issue
  abierto, y `review-<pr>-<sufijo>/` de un PR abierto. Un worktree de un issue ya cerrado sigue valiendo si su rama tiene
  un PR abierto. Todo lo demás es suelto: lo que no es un worktree registrado, un registrado con otro nombre, con un
  número que GitHub no conoce (`2024-notas/`) o anidado (`feat/…`), y el `<N>/`, `<N>-test/` o `review-…/` de un
  issue o PR que cerró, que se marca con "`cleanup.sh --delete` lo limpia" (el `cleanup.sh` del kit no borra lo que tenga
  cambios sin commitear, commits sin subir o un agente vivo). Lee GitHub con `gh` (solo lectura, un pedido por issue);
  si no puede (sin red o sin sesión), no adivina: lista aparte lo que depende de GitHub como "sin leer" y no dice que
  no hay nada fuera de lugar. Lista también los worktrees de revisión
  (`<repo>-revision-<pr>-<sufijo>` o `<repo>-review-<pr>-<sufijo>`) que quedaron al lado del repo; los registros de worktree cuya carpeta ya no existe
  (`git worktree prune` los quita); y las sesiones de `~/.cache/bk/tmp/` con su antigüedad, marcando como `(vieja)` la
  que lleva más de 7 días sin cambios (`--dias N`). `--codex` suma lo que dejó Codex en `~/Documents/Codex/`
  (`BK_CODEX_DIR`): lo escribe Codex, no `bk`, por eso es opcional. Sale en 0 aunque haya sueltos.
- **El tamaño** es el aparente (`du`): los `node_modules` de pnpm son clones que comparten bloques, así que al borrar se
  libera menos de lo que suma, y el aviso lo dice.
- **Lo que no hace**: no mueve los worktrees (siguen en `<repo>-wt/`, de donde sale el nombre del proyecto), no borra
  (limpiar es `cleanup.sh --delete` del kit, o `lib/branches.py sweep` para los worktrees terminados).

## main protegido (`bk land`)
Varias sesiones trabajan a la vez sobre este repo. Nadie edita el checkout de `main` ni commitea en `main`: cada sesión
trabaja en su rama y su worktree (`git worktree add -b <rama> ../barrilete-workspace-wt/<rama> main`) y entra con `bk land`.
- **Claims**: al editar un archivo en un worktree, el hook de Claude Code (`.claude/settings.json`) lo registra a nombre de
  la rama. Si otra rama que empezó antes también lo modifica, le avisa al agente que no corra los checks todavía.
- **Orden**: una rama espera a las ramas activas que empezaron antes que ella y comparten algún archivo. Es un solo
  orden por hora de inicio, así que no hay deadlock. Las ramas sin actividad en 3 h o sin worktree no bloquean.
- **`bk land --wait`**, desde el worktree con todo commiteado:
  1. espera su turno;
  2. con el mutex de `main` tomado, rebasa sobre `main`;
  3. corre `lib/checks.sh`, una sola vez;
  4. hace el fast-forward;
  5. anota la rama y su commit (`~/.cache/bk/landed.json`): la limpieza sola borra el worktree y la rama cuando
     ya no corre nada ahí (ver *Ramas que se borran solas*).
  Si choca, el choque queda en su worktree: `main` nunca queda a medias.
- **Qué devuelve `bk land`**: 0 entró · 3 en cola · 4 choque en el rebase · 5 checks en rojo · 6 no pudo hacer el fast-forward.
- **`bk claims`** muestra quién modifica qué y quién espera a quién; `bk release` suelta los claims de una rama.
- **El hook de git** (`githooks/reference-transaction`, con `git config core.hooksPath githooks`) rechaza cualquier
  cambio de `main` que no venga de `bk land` (salvo el avance exacto, fast-forward, a `refs/remotes/origin/main`, abajo), aunque uses `--no-verify`, y no deja reescribirla. La salida de
  emergencia es `BK_MAIN_OK=1`.
  - **Traer `main` desde GitHub**: `git fetch origin && git merge --ff-only origin/main` (o `git pull --ff-only`) pasa por
    el hook sin `BK_MAIN_OK`: deja avanzar `main` solo si el commit nuevo es exactamente `refs/remotes/origin/main` y
    desciende de `main`. Siguen frenados los commits locales, reescribir `main` y moverla a cualquier otro commit. Si el
    hook frena y el merge ya había cambiado los archivos, `main` queda atrás de ellos: corré `git fetch origin` y repetí
    `git merge --ff-only origin/main` (el mensaje del hook lo dice).
  - **Límite conocido**: el hook solo puede comparar con `refs/remotes/origin/main`. Mover esa ref a mano
    (`git update-ref refs/remotes/origin/main <commit local>`) y después `main` ahí cuela un commit local en `main`, igual que
    `BK_MAIN_OK=1`: es saltear la guarda a propósito, y se acepta. Lo mismo un `git push origin <rama>:main` a mano, que
    deja `origin/main` en un commit sin `bk land`. El hook solo mira `origin` (no otro nombre de remoto). Traer y mover `main` en la misma transacción no pasa.

## Cuentas (`bk account`, port de bk-shell#17)
Los chats y los agentes pueden usar otra cuenta de Claude Code o de Codex, y pueden correr dos a la vez; las conversaciones son
las mismas (`/resume` y `bk s` ven todas).
- `bk account new claude trabajo` crea la cuenta en `~/.local/state/bk/accounts/trabajo` y abre su login. Lo compartido
  (`projects/`, settings, `CLAUDE.md`, skills, hooks) es un symlink a `~/.claude`; las credenciales son propias.
  Sin nombre (`bk account new claude`) se nombra sola: `claude-2`, `claude-3`… (la de siempre es la 1).
- `bk account use trabajo` la usa en **el espacio del proyecto** de acá: los agentes y chats que lances desde ahí corren con
  ella (`bk account use default [claude|codex]` vuelve a la de siempre; con Orca `--relaunch` no relanza el chat abierto).
  Con `--global` es **toda la máquina** y cada espacio deja de tener la suya de esa IA.
- `bk run … --account X` solo para un lanzamiento (también `fix`, `review`, `plan`, `orchestrate` y `chat`).
- `bk account` las lista con su mail y marca las que tienen sesión iniciada. `bk account login <cuenta>` rehace el login de
  una; `bk account login default`, el de la de siempre (`~/.claude`). Si dos cuentas muestran el mismo email, en la práctica
  son una sola.
- **Orden**: gana la más específica: `--account X` > la de la terminal (la heredan los agentes que lanza un chat con otra
  cuenta) > la de toda la máquina > la de siempre. La de toda la máquina queda en
  `~/.local/state/bk/accounts/.global.json`, por IA.
- **Claude cambia al instante** (macOS, con el llavero): Claude Code lee sus credenciales del llavero cada vez que las
  necesita, así que `--global` no le da a Claude una carpeta aparte: pone el token de la cuenta elegida en la entrada de
  `~/.claude` («Claude Code-credentials») y su `oauthAccount` en `~/.claude.json` (el resto de ese archivo no se toca).
  Los Claude abiertos con `~/.claude` siguen con la cuenta nueva sin relanzarse, en la misma conversación; los chats
  nuevos salen con `~/.claude`, y `--account` con la cuenta que está ahí también. Antes de sacar la que estaba, guarda
  de vuelta su token (Claude lo renueva mientras corre) en su entrada del llavero; la de siempre, en
  `bk-cuenta-default-claude` y `~/.local/state/bk/accounts/.default-claude.json`. Cuál está en `~/.claude` queda en
  `.live.json` (`bk account`/`accounts.py live claude`). Una cuenta sin sesión no se pone (falla sin tocar nada); si en
  `~/.claude` hay otra cuenta que la anotada (un `/login` a mano), no la guarda encima y avisa. Un chat que se lanzó
  con carpeta propia sigue con su cuenta hasta que lo abras de nuevo. `bk account login
  default` vuelve antes a la de siempre; el login de la que está en `~/.claude` la recarga ahí. Un chat de Codex ya
  abierto sigue con la anterior hasta que lo abras de nuevo, y sin llavero (`security` no anda) todo queda como antes, una carpeta por cuenta.

## Lo que te espera (`bk monitor` · `bk checkpoints`)
- `bk monitor`: pantalla para el otro monitor. Arriba *Te esperan* (preguntas, permisos y checkpoints, con el comando
  para contestar); después agentes y chats en tablas, las tareas, los desvíos en vivo agrupados (los graves suenan) y el
  costo de hoy. La memoria libre va en el encabezado.
- `bk checkpoints` (`--json`): planes por aprobar, reviewers propuestos, PRs para revisar o mergear y lecciones, cada uno
  con su comando. Es la misma lista que *Te esperan*.
- Los PRs salen de una caché (`~/.cache/bk/checkpoints_prs.json`) que `bk _prs` baja de GitHub: tus PRs abiertos con
  CI en verde y una review sin bloqueantes ni commits posteriores, y las reviews que te pidieron. `bk checkpoints` y
  `bk monitor` lo lanzan en segundo plano cuando la caché tiene más de 2 minutos, así que con el monitor cerrado se
  actualiza recién al correr `bk checkpoints`. Sin red, la caché queda como estaba. Test: `tests/test_prs.sh`, con un
  `gh` falso.

## Supervisión local (`bk supervisor`)
`bk supervisor propose` lee un `bk.supervisor-plan.v1` cerrado desde stdin. `bk supervisor approve <run_id>` presenta el plan en una terminal humana separada y reserva issues/PRs y slots bajo un lock atómico: máximo tres implementadores, una review por PR. Si no hay slots, queda en cola; los hotfix van primero y no interrumpen. `bk supervisor status` muestra el estado local, con los leases de cada plan, y `cancel` libera una propuesta o reserva con confirmación humana, solo antes de que se reclame o arranque cualquiera de sus leases. El store y el bus están bajo `~/.local/state/bk/supervisor/` (o `XDG_STATE_HOME`); los planes terminados y los eventos se retienen 30 días. Una alta del bus cortada a mitad (la última línea sin fin de línea) se descarta; cualquier otra línea inválida frena sin modificar nada.

Al reservar, cada asignación (relanzamientos incluidos; los subagentes implementadores no se habilitan por ahora, ver ADR-003) recibe un lease `reserved`. En Claude Code, `session_mark.py` (hook de `SessionStart` y `SessionEnd` de `.claude/settings.json`) escribe `sessions/claude-code-<session_id>.json` en el estado del supervisor (0600, escritura atómica, solo metadatos) con el PID del proceso `claude`, su hora de inicio y `BK_RUN_ID` y `BK_LEASE_ID` si son válidos, y `implementer_guard.py` (`PreToolUse` sobre `Agent`) niega un subagente `implementer` o `implementer-light` dentro de una sesión lanzada por `bk` con lease. El adaptador sigue sin registrarse y `bk run` sin reservar. El ciclo es `reserved → running → stale → completed|released`: un adaptador de harness confirma el inicio (PID con su hora de inicio y sesión del harness) y renueva el heartbeat cada 60 s en el estado, sin escribir eventos. `bk supervisor reconcile` marca `stale` un lease sin heartbeat por más de 5 minutos, sin soltar issue ni slot; si después llega un heartbeat con la misma identidad (PID, hora de inicio y sesión) y el adaptador confirma el proceso y la sesión vivos, vuelve a `running` y deja un evento `lease.recovered`. Lo libera (`released`) solo si verifica que el proceso y la sesión del harness ya no existen; si no puede verificarlo, lo informa en `needs_human`. No hay liberación forzada. Un plan se cierra cuando todos sus leases terminan, y eso promueve la cola. Hoy no hay ningún adaptador verificado (`verified_harnesses` vacío en `status`): ningún lease puede arrancar ni cerrarse, y `bk supervisor` no lanza agentes. `--dry-run` solo valida o muestra (`reconcile --dry-run` informa sin escribir).

`bk run <issue> --supervised <run_id> <lease_id>` es la entrada al lanzamiento supervisado desde el worktree del
plan aprobado. Reclama el lease antes de crear el proceso. Para Agy headless, enlaza el ID del `init` de
`stream-json` con su marca de sesión principal y comprueba PID y hora de inicio. Si falta evidencia, el lease
conserva issue y slot y `bk supervisor reconcile` informa el caso en `needs_human`. Esta entrada permanece cerrada
mientras se completan las barandas del ADR-003. `/orchestrate` usa esta entrada cuando despacha una asignación
de Agy de un plan aprobado por el supervisor, con el worktree y el lease de esa asignación. El store y el bus del supervisor quedan en la máquina que reserva el lease.

## Retroalimentación (`bk learn`)
`bk routing dispatch` y `bk routing outcome` leen un objeto JSON por stdin y anexan eventos validados al store local
`${XDG_STATE_HOME:-~/.local/state}/bk/routing/events.jsonl`; `bk routing summary` muestra métricas de la ventana reciente
y el archivo de agregados mensuales, sin IDs de tarea, issue o repo. Ningún evento individual dura más de 180 días: cuando la línea más
vieja de una tarea (`run_id` + `task_id`) vence, la tarea entera se suma a `aggregates.json` (celdas por mes y
proveedor/modelo/harness/rol/tipo/área, con conteos de conocidos y desconocidos, sin IDs ni texto) y sus líneas se
borran. `dispatch` y `outcome` anexan primero y compactan bajo el mismo lock; `summary` compacta antes de leer.
`bk routing compact [--dry-run]` lo hace a
mano (o solo cuenta qué haría) y `bk routing aggregates` muestra los agregados. Todo pasa bajo un `flock` del store, y la
compactación se puede cortar en cualquier punto: la próxima operación la termina o la deshace, y repetirla no cuenta dos
veces. `bk --dry-run routing dispatch|outcome` solo valida; `bk --dry-run routing compact` informa sin escribir. Este registro no se sincroniza ni se envía a los proveedores. El contrato y sus gates siguen propuestos en
[`ADR-002`](docs/decisions/ADR-002-retroalimentacion-del-ruteo-local.md); estos comandos no despachan agentes.

`lib/learn.py` lee los transcripts y registra desvíos en el vault de Obsidian (`~/Documents/Obsidian Vault/agents`):
barandas, verificaciones fallidas, contratos de subagentes (patrones automáticos) y tus correcciones, rechazos
e interrupciones (para leer en el resumen del día). Un patrón repetido ≥3 veces en 14 días propone una lección (salvo el ruido que se cuenta más abajo),
una por tipo, firma y proyecto, cada una en su archivo (`agents/lessons/<nombre>.md`): el nombre sale del tipo y la
firma, y si ya está tomado lleva el proyecto al final (sin proyecto, `sin-proyecto`) y después un número; no pasa
de 60 caracteres y nunca pisa otra lección (tests: `tests/test_learn_names.sh`). Las que marcás `accepted` con su regla pasan a `agents/INDEX.md`, que Claude Code importa desde `~/.claude/CLAUDE.md`.
`bk lessons` es la bandeja de revisión humana, por corrida: sin argumentos lista las que esperan, una tarjeta por lección (tipo, proyecto, veces y fechas, qué intentó o qué pasó, y la regla que se propone; el texto se ajusta a la pantalla) (también salen en
`bk checkpoints` y en *Te esperan* de `bk monitor`), `show <nombre>` la explica (`--raw`, el archivo tal cual), `accept <nombre> [--rule "…"]` la acepta
(exige la regla, deja `accepted_by` y rehace `INDEX.md`) y `retire <nombre>` la retira (`learn` no vuelve a proponerla).
`accept` y `retire` fallan desde un agente o una tarea `bk` (`lib/human_cli.py`), también con `!` dentro del chat de Claude Code: van en una terminal aparte: nada se aprueba solo, y `learn` nunca
escribe `accepted`. `/orchestrate` corre `bk learn --run <run>` una vez, al terminar (`<run>` es el de su retro,
`YYYYMMDD-HHMM`) y le reporta la línea final `resultado: corrida <run> · …` (`sin novedades`, o las propuestas y desvíos
nuevos); sin `--run`, la corrida es manual y sin id: `learn` no toma `BK_RUN_ID`, que es el UUID del plan del supervisor y no el id de la retro. Con `--run`, repetir el id no hace nada (marca en
`~/.local/state/bk/learn/runs/<id>.json`, o `BK_LEARN_DIR`) y cada lección nueva trae `run:` y `origin: auto`. Un
`flock` (`learn/lock`) cubre todo lo que reescribe el vault: `learn` que lo encuentra tomado sale con 0 sin hacer nada
(la próxima retoma desde los offsets) y `accept`/`retire` esperan hasta 10 s. Tests: `tests/test_learn_run.sh`.
La bandeja se revisa una vez por día (ws#94): `bk monitor`, al abrirse, lanza `bk learn --daily --quiet` en segundo
plano si la marca `learn/daily.json` no es de hoy (`BK_LEARN_DAILY_OFF=1` la apaga); `learn --daily` repite esa
comprobación bajo su lock, así que dos monitores abiertos no duplican, y solo deja la marca si terminó bien. Las
propuestas nuevas salen en *Te esperan*; para mirarlas con una recomendación cada una, pedile a un chat que revise
`bk lessons`: aceptar o retirar sigue siendo tuyo, en una terminal aparte. No va con `--run` (la diaria es por fecha;
la corrida del orquestador, por id). `learn` no propone como lección lo que ya cubre otra cosa (`NO_PROPONER` en
`lib/learn.py`: baranda, hook, verificación fallida, loop y «¿trabado?», ws#98); sigue contándose en `agents/patterns.md`. Tests:
`tests/test_learn_daily.sh`.
Además, cada desvío de una sesión de un proyecto con el kit, y cada hallazgo de las reviews de los repos de
`~/.config/bk/retros.json`, va al store de ese proyecto como evento v1 (ADR-007 del kit, `lib/learn_store.py`). Lo
escribe el `scripts/agents/learning.py` del proyecto, así que el store (`local` o `branch`), el nombre y el validador
son los del kit; un proyecto sin ese script no recibe nada. Solo metadatos: el tipo del desvío en `class`
(`guardrail-block`, `user-correction`…), el modelo de la sesión (en un hallazgo, el de la sesión que abrió el PR; si no
se sabe, `unknown`), `harness: claude-code`, el rol, el `area:` del issue de la rama y `evidence_ref` (la ruta del
transcript, solo su nombre con store `branch` porque la ruta lleva tu usuario, o la URL del PR); nunca texto del transcript, tuyo o de la review. El vault queda como vista personal y sus
eventos viejos no se migran. No manda lo de antes de su primera corrida ni repite eventos, tampoco con `--rebuild`
(estado en `~/.cache/barrilete/learn-store.json`). Con store `branch`, subirlo es `learning.py push` del proyecto.
Tests: `tests/test_learn_store.sh` (usa el `learning.py` del main de `~/barrilete-kit`, o `BK_KIT_REPO`).
`bk learn effect` mide si cada regla que aplica un proyecto baja los hallazgos de review que dice evitar (ADR-006 D10
del kit). Las reglas son las `accepted` de barrilete-rules en el SHA del `.barrilete/rules.lock` de cada repo de
`~/.config/bk/retros.json` (se clona una vez por SHA en `~/.cache/bk/rules/`) más las de `.barrilete/rules/`, según su
`scope`; ya no lee las lecciones del vault. Por regla: hallazgos de sus `classes` por ronda (y qué parte del total
son) en los PRs abiertos antes y después de `accepted`, y, si tiene `check`, cuántas corridas fallan según los eventos
`check_run` de `.barrilete/learning/events.jsonl` (sin eventos: "sin datos"). Al final dice qué parte de los hallazgos
cae en `other` y qué etiquetas usan las reviews que no están en `classes.yml`. Escribe `agents/efecto.md`; las que dan
*no baja* son para pasar a check, reescribir o retirar (decide la persona). Tests: `tests/test_effect.sh`.
`bk bitacora [tema]` le escribe `/bitacora <tema>` al chat de Claude donde lo corrés, y
la skill `bitacora` del kit (barrilete-kit#343) guarda lo de esa conversación como una entrada de `docs/bitacora.html`,
en la sección del tema. Sin tema, el chat propone uno y te lo confirma. `--to <terminal>` se lo pide a otro; si
esa terminal no es un Claude (el hook no tiene su estado), lo dice y no escribe. Con un
menú abierto en el chat no escribe nada (el Enter elegiría la opción marcada). Reemplaza a la bitácora de agentes
generada (la de `lib/` y la del kit en `scripts/agents/`, que #343 sacó). Tests: `tests/test_bitacora.sh`.

## Consumo de Claude Code y de Codex (`bk insights ingest`)
`bk insights ingest` guarda el consumo de tokens en un store SQLite propio, `${XDG_STATE_HOME:-~/.local/state}/bk/insights/usage.db`
(base 0600, carpeta 0700, `lib/insights_store.py`): Claude Code borra sus transcripts a los 30 días y lo que no entra acá se
pierde. Es el contrato de [`ADR-004`](docs/decisions/ADR-004-insights-consumo-de-tokens.md): un evento por `message.id`
(`usage_events`) y, por archivo leído, su ruta, offset, tamaño y líneas rotas (`ingestion_sources`), con `schema_version`
y migraciones hacia adelante. **Solo metadatos**: contadores, ids, modelo, proyecto y tiempos; ninguna columna guarda el
contenido de un mensaje. Un campo que el transcript no trae queda en `null`, nunca en 0.

- Lee `~/.claude/projects/**/*.jsonl`, subagentes incluidos (cuentan en la sesión que los lanzó), de forma incremental por
  offset. Deduplica por `message.id` en todos los archivos a la vez (una sesión retomada copia el historial) y, si un
  mismo mensaje aparece varias veces (streaming), queda el de mayor `output_tokens`. Un archivo que se acorta se relee desde
  cero sin duplicar; una línea sin su salto final (a medio escribir) se lee cuando se completa. Lee por bloques de 256 KiB (no
  carga el transcript entero) y `occurred_at` es siempre `AAAA-MM-DDThh:mm:ss.mmmZ` (UTC), también en el backfill.
  `<synthetic>` se descarta.
- Importa la caché de `bk stats` (`~/.cache/barrilete/stats.json`, los últimos 60 días; ya no se escribe, #111: si el archivo existe se sigue importando) como `quality: backfill`: sin sesión
  ni razonamiento. Es el mismo `message.id` que el del transcript, así que donde el transcript existe gana el `reported`.
- Lee `$CODEX_HOME/sessions/**/rollout-*.jsonl` (`lib/insights_codex.py`, ADR-004): un evento por `token_usage_record`
  (`codex:<response_id>`, `reported`), con el modelo del `turn_context` de ese turno (un rollout puede cambiar de modelo a
  mitad) y el proyecto de `session_meta.cwd`. `input_tokens` de Codex incluye la caché, así que va como `input − cached` a
  `input_tokens` y `cached` a `cache_read_tokens`; la salida ya incluye el razonamiento. Solo en el tramo anterior al primer
  record (o en un rollout sin ninguno) hay eventos `derived`, uno por `token_count` con `last_token_usage`
  (`codex:<sesión>:<ordinal>`); un `token_count` sin `info`, o que repite el acumulado, no cuenta. Un rollout que cambió se
  relee entero (por bloques) y uno sin cambios no; una línea a medio escribir espera a completarse.
  **Conciliación** (`codex_reconciliation`): la suma de los eventos, sin la llamada de compactación (entra en el record pero no
  en `total_token_usage`), se compara con el último `total_token_usage` del rollout: `ok`, `mismatch`, `reset` (el acumulado
  retrocedió) o `unverified` (sin acumulado). Lo que no concilia queda marcado, nunca se corrige; el resumen de `ingest` cuenta
  los rollouts sin conciliar.
- Corre a pedido y antes de cada consulta interactiva de `bk insights` (`summary`, `trend`, `breakdown`, `export`, `doctor`;
  `--no-ingest` la saltea); idempotente (ingestar dos veces da los mismos totales; los de hoy coinciden con `bk tokens`) y toma un lock
  (`usage.lock`): si ya hay otra ingesta, avisa y sale con 0. Nunca corre en un hook. `--json` imprime el resumen.

**Precios del costo «≈ API» (`model_prices`, `lib/prices.py`).** El costo es una referencia de cuánto saldría por API, nunca
lo que se paga, y la etiqueta es siempre «≈ API». Los precios viven en la tabla `model_prices` del store (proveedor, modelo,
categoría de token —`input`, `output`, `cache_read`, `cache_write_5m`, `cache_write_1h`—, USD por millón, `valid_from` y
fuente; la migración 4 la crea con los precios que tenía `usage.PRICES`, vigentes desde el principio). `cost()` toma la tarifa
vigente el día del evento: cambiar un precio es **agregar una fila** con su `valid_from`, y los tokens históricos no se
mueven; solo cambia el costo desde esa fecha. Un modelo sin tarifa completa (por ejemplo, Codex) no cuesta 0: el costo es
N/D (`None`) y no suma; un día, un proyecto o un total solo con modelos sin tarifa también es N/D (`bk stats` lo muestra como «N/D», nunca `$0.00`; en JSON viaja como `null`). `bk tokens` y `bk stats` usan esta misma función; sin store usan la semilla.

**`bk tokens` y `bk stats` leen del store** (decisión 1 del ADR-004, #129): `lib/usage.py` calcula el día de hoy y `lib/stats.py` todo el historial desde `usage_events` (solo `harness = 'claude-code'`, por la capa de `lib/insights.py`: `claude_groups` y `claude_sessions`), con las mismas cuentas de antes: `bk tokens` cuenta los tokens sin las lecturas de caché y `bk stats` con ellas. Una persona que corre `bk tokens` o `bk stats` ingiere antes de leer; `bk monitor` y `bk tokens --json`, que no ingieren, muestran lo último ingerido: nada ingiere solo, así que se actualiza cuando alguien corre una consulta o `bk insights ingest`. **Sin cachés propias** (#111): `bk tokens`, `bk stats` y `bk metrics` ya no guardan `~/.cache/barrilete/usage-<fecha>.json`, `~/.cache/barrilete/stats.json` ni `~/.cache/bk/metrics.json`, y sin store no hay números de reserva: `bk tokens --json` abre el store en solo lectura y, si no existe, lo tiene tomado una ingesta, es de otro schema o está roto, no crea nada: devuelve `tokens` y `cost_usd` en `null` y el motivo en `error`, nunca cero (ADR-004, decisión 7), y `bk monitor` lo muestra como N/D; un día con consumo y todo sin tarifa también trae `cost_usd` en `null` (N/D, no `0.0`), y con alguna tarifa el parcial (`unpriced_models` dice qué falta); con el store sano y sin consumo hoy sí es cero (`error` es `null`), y `bk stats` avisa por stderr (`bk stats: no pude leer el store…`) y sale con 1 (la pantalla de curses sigue con lo último que leyó). Los archivos viejos no se tocan: se pueden borrar a mano; solo `stats.json`, si existe, lo sigue leyendo el backfill del store (arriba), que ya no se vuelve a escribir. Diferencia con lo de antes: `bk stats` cuenta una sesión por `session_id` de los eventos (las filas del backfill no tienen sesión y un subagente es de su sesión madre, no una sesión aparte).

### Atribución (`bk insights attribute`)
`bk insights attribute` recalcula a qué tarea, rol, issue y PR pertenece cada sesión del store (`lib/insights_attribution.py`) y lo
guarda en `attribution_links`: `session_id`, `project`, `task_id`, `role`, `issue`, `pr`, `level`, `method`, `evidence` y `ts`.
`level` es `inferred` o `unattributed` (`direct` queda para cuando el hook anote el `session_id`, otro issue); `evidence` dice
qué sostiene el vínculo. Fuentes, de más a menos fuerte (`method`):

- `task-window`: la carpeta de la sesión es el worktree de una tarea (`task.json`, kit/ADR-005) y la sesión cae entre su
  `created` y su `closed`.
- `command`: el primer `/implement-issue N` (issue N) o `/review-pr N` (PR N) de la sesión.
- `branch`: la rama `<algo>/N-…` (issue N).

La ventana solo se exige en `task-window`; comando y rama atribuyen sin mirar el horario (enmienda 2026-12-02 de ADR-004).
Con varias tareas del mismo número: `ambiguous`. Con dos o más tareas que cubren la sesión, como dos en el mismo worktree
con horarios solapados, también queda `unattributed` (`ambiguous`): no se elige una. El rol por comando sale del comando
(`/review-pr` → `review`, `/implement-issue` → `implement`); por rama, de la tarea. Sin nada de eso, `none`. Nunca se reparte consumo. Los subagentes heredan: sus eventos llevan el `session_id` de la
sesión madre y no tienen vínculo propio. Del prompt solo se guardan el número del comando y la rama.

Recalcular no pierde historia: un vínculo que cambia marca el anterior con `superseded_at` y agrega el nuevo (una sola fila
vigente por sesión), y una sesión cuyo transcript ya se borró conserva el suyo. Es a pedido, con el mismo lock que `ingest`.

### Consultas (`bk insights summary|trend|breakdown|export|doctor`)
`lib/insights.py` es la capa de consulta sobre el store (#127; `efficiency` y `bk metrics`, abajo, #128; `mark` y `compare` son de #110):

- `summary`: eventos, tokens por categoría (entrada sin la caché, salida, caché leída y escrita), costo ≈ API y cobertura
  (tokens atribuidos y sin atribuir, eventos por `quality`).
- `trend --group-by day|week`: lo mismo por día o por semana (desde el lunes), **en hora local**. Cada fila trae las marcas de
  su período (`marks`) y el texto las lista debajo con un ◆: así se ve dónde cayó un cambio en la serie.
- `breakdown --by model|provider|role|project|session`: ordenado por tokens. El rol sale del vínculo vigente de `attribution_links`. Con `session` cada fila es una sesión en un proyecto (`key` es el id de la sesión y también salen `project` y `role`; lo que no tiene sesión, el backfill, va junto como «(sin sesión)»).
- `export --format json|csv`: eventos y vínculos (con el historial de los reemplazados), marcas, desenlace de los PRs y precios; es el
  backup del store. En json salen todas las tablas; en csv una por vez (`--table events|links|marks|pr_outcomes`, por defecto
  eventos). Lo desconocido sale `null`/vacío, no 0.
- `doctor`: cobertura por fuente (cuántos eventos y de qué fechas), harnesses en uso sin ingesta (hoy Gemini: se detecta por
  `~/.gemini/tmp/*/chats`), errores de `ingestion_sources`, conciliaciones de Codex que no cierran, modelos sin tarifa, sesiones sin
  vínculo y forks de Codex que arrancan con el acumulado del padre (decisión 9 del ADR; lo lee de los rollouts ya ingeridos).

- `efficiency --unit pr [--repo R] [--refresh]`: ver *Eficiencia por PR* abajo. `compare` y `efficiency` leen los PRs de la misma tabla
  (`pr_outcomes`), cuentan la misma unidad y comparten `--refresh` y `--repo` (ver *Los PRs en el store* abajo).
- `mark <ref> "<nota>"` y `marks`: marcan un cambio en el store (un commit, un ADR, una lección aceptada) y las listan. `--at AAAA-MM-DD`
  fija el día; sin él, un hash toma la fecha de su commit (en la hora local, en el repo de la carpeta; si git no lo conoce ahí, o la ref empieza con `-`, pide
  `--at` en vez de inventar la fecha de hoy) y lo demás es de hoy. `--kind commit|adr|lesson|other` (por defecto: un hash es `commit`,
  `ADR-<n>` es `adr`, el resto `other`). Repetir la misma marca (mismo ref y nota) no la duplica; con otro `--at` o `--kind` corrige la
  que ya estaba. La ref llega a 200 caracteres y la nota a 500.
- `compare --before AAAA-MM-DD..AAAA-MM-DD --after AAAA-MM-DD..AAAA-MM-DD` (o `--around <marca>`, el id o la ref de una marca: `--window N`
  días a cada lado, 14 por defecto; el día de la marca es del «después»): para cada período, **tokens y costo ≈ API por PR mergeado**
  con `n`, p50 y p90 (rango más cercano), la cobertura de la atribución y la mezcla de roles y modelos. La unidad es un issue con
  todos sus PRs (un PR que no cierra un issue es su propia unidad), cuenta si tiene algún PR mergeado, cae en el período de su último
  merge (día local) y suma el consumo de las sesiones que la atribución ata a esos PRs o al issue, también los PRs cerrados sin merge
  (retrabajo). El consumo sin atribuir no se reparte: baja la cobertura. `n` es la cantidad de unidades con tokens; `merged_prs`, los
  PRs mergeados del período. **Con `n < 20` de algún lado** el resultado dice «muestra insuficiente» y no da un porcentaje; el lado
  con `n < 20` tampoco da p50 ni p90, solo `n` y totales. Con `n ≥ 20` de los dos, el cambio porcentual del p50 de tokens y de costo.
  **Sin tarifa es N/D, nunca 0:** una unidad con tokens sin tarifa cuenta en `n` y en los tokens, pero queda fuera de los percentiles de
  costo (que salen de las unidades con tarifa y piden 20 de ellas: `cost_priced_units`) y del total, que pasa a ser parcial
  (`cost_usd_total_partial`, «≥ … (parcial)» en la tabla); `cost_unpriced_units` dice cuántas quedaron afuera. En la tabla, `N/D` es que
  faltan unidades con tarifa para el percentil de costo y `—` es muestra insuficiente. Si no hay muestra porque `pr_outcomes` está vacío o
  ningún PR es del `--project` pedido, `hint` (y una línea «por qué:») lo dice y manda a `--refresh` / `--project`. Si los períodos
  tienen distinto largo o el «después» llega al futuro, `warnings` (y una línea «aviso:») dice que los totales no son comparables y los
  p50 por PR sí.
  Lleva siempre el aviso «correlación, no causalidad» y no saca conclusiones. Acepta `--project` (el proyecto sin el sufijo
  `#<worktree>`), `--provider`, `--model` y `--role`, y `--json`. Los dos períodos no pueden solaparse y el «después» va después del
  «antes» (si no, error de uso).
  Los PRs viven en el store (`pr_outcomes`, ver *Los PRs en el store* abajo). **Reproducible desde un export:** `compare --from-export ARCHIVO` (el JSON de
  `export --format json`) corre la misma comparación en un store temporal, con los precios del export, sin ingerir, sin `gh` y sin
  tocar el store real.

Filtros comunes: `--since` y `--until` (`AAAA-MM-DD`, días locales, los dos inclusivos), `--project`, `--provider`, `--model` y
`--role` (`sin-atribuir` es lo que no tiene rol); todos aceptan `--json` (las filas de `trend` y `breakdown` salen en `rows`).
El costo ≈ API se calcula por grupos de (día local, modelo) con el precio fechado de `model_prices`; sin tarifa, sin modelo o
sin fecha es **N/D**, nunca 0: esos tokens salen aparte (`cost_unpriced_tokens`, «sin tarifa») y no suman. Lo no atribuido
(`(sin atribuir)`) y el modelo nulo (`(desconocido)`) se muestran con su nombre y la cobertura. Un error de uso sale con 2.

La ingesta incremental corre antes de cada consulta. Con el lock del store tomado (otra ingesta o una atribución) avisa por
stderr y consulta igual, sin esperar; `--no-ingest` la saltea. Decidido por @lautioliver (2026-12-02): `bk monitor` lee
el store **sin** ingerir. `bk insights attribute` no corre solo en las demás consultas: tras ingerir, las sesiones nuevas aparecen
sin atribuir hasta correrlo (`doctor` cuenta las que no tienen vínculo). La excepción es `efficiency` (y `bk metrics`): tras la ingesta
previa, y solo ahí (no con `--no-ingest`), atribuye las sesiones nuevas, porque la fila de un PR sale de esos vínculos. 100.000 eventos: `summary` en menos de 1 s.

### Eficiencia por PR (`bk insights efficiency --unit pr`, alias `bk metrics`)
`lib/insights_efficiency.py` (#128, decisiones 1 y 5 del ADR): una fila por **PR mergeado** con los tokens (entrada + salida +
caché leída y escrita, decisión 7) y el costo ≈ API de las sesiones que la atribución ata al PR (`pr`) o a su issue (`issue`).
Los tokens salen del store, ya no de los transcripts; los PRs, de `pr_outcomes` (#136: la misma fuente y la misma unidad que `compare`; ya no hay caché de `gh` ni `gh_prs`: `lib/metrics.py` no escribe `~/.cache/bk/metrics.json`). Sin `--refresh` no usa la red; `--refresh [--repo R]` trae los PRs de `gh` a `pr_outcomes` antes, igual que `compare`. Sin PRs en el store avisa por stderr y manda a `--refresh`. Se muestra lo mismo que antes:

- **rondas**: el máximo entre las reviews publicadas en GitHub y las sesiones `/review-pr`; **bloq**: los bloqueantes de esas reviews.
- **desvíos**: los eventos de `bk learn` de las sesiones del PR y los `contract_*` de su issue.
- **lecciones** (`--json`, `lessons`): los PRs empezados antes y después de aceptar cada lección. Si una regla funciona lo mide `bk learn effect`.

Un issue con varios PRs es **una fila**, la del último PR mergeado (sin ninguno, el último): suma sesiones, reviews y desvíos de todos
(`prs` los lista). Los PRs cerrados sin merge del issue son retrabajo: `rework_prs` y `rework_cost` (lo que costaron las sesiones
atadas directo a ellos). Siempre se muestran `n` (PRs mergeados con consumo), la cobertura (qué parte de los tokens del store
está en un PR), el consumo **sin atribuir** (sin vínculo, o backfill sin sesión) y el **atribuido sin PR** (un issue que todavía no tiene
PR), cada uno con tokens y costo, y los **issues mergeados sin consumo atribuido** (n es por fila de issue, no por PR; cuenta solo los
mergeados desde el primer evento del store y dentro de `--since`/`--until`). **p50 y p90** de costo y de tokens (rango más cercano)
solo con `n ≥ 20`; con menos, solo `n`. Lo sin tarifa es N/D y no suma al costo: un PR sin ninguna tarifa tiene costo N/D (`null` en el JSON), no entra al p50 y p90 de costo (`cost_excluded` dice cuántos quedaron afuera) y tampoco entra al promedio de costo de `lessons` (`sin_costo` dice cuántos quedaron afuera de cada lado; si un lado no tiene ningún PR con tarifa, su `costo` es `null`, no 0). `bk metrics [--json] [--repo R] [--refresh]` es el
alias, con las mismas opciones y filtros (`--since`, `--until`…), y como todas las consultas ingiere lo nuevo antes (`--no-ingest` lo saltea); `--json` trae `prs`, `lessons`, `accepted` y `coverage`.

### Los PRs en el store (`pr_outcomes`, #136)
Una tabla para `compare` y `efficiency`: por PR, su proyecto, el issue que cierra (el primero, si cierra varios), el estado
(`merged`, `closed` sin merge u `open`), cuándo se mergeó, su título y cuándo se abrió, cuántas reviews publicadas tiene y los
bloqueantes de cada una (JSON, una entrada por review; `null` si el cuerpo no habla de bloqueantes). **La unidad** es la misma en las
dos (decisión 5 del ADR): el issue con todos sus PRs, o el PR solo si no cierra un issue; la fila va al último PR mergeado y los PRs
cerrados sin merge del issue son retrabajo. Una sesión atada a un PR va a la unidad de ese PR; atada a un issue, a la de ese issue.
Dos opciones con el mismo sentido en las dos consultas:

- `--refresh`: antes de consultar, trae de `gh pr list` (hasta 1000 PRs; avisa si llegó al límite) los PRs del repo de `--repo`; sin
  `--repo`, los de los proyectos del store (o el de `--project`) que tienen un repo de GitHub en `~/<proyecto>` o en un workspace de
  Orca, y si ninguno lo tiene, el de la carpeta actual. Si `gh` falla en un repo, avisa y consulta lo que hay. Sin `--refresh` no se usa
  la red: los PRs son los que estén en el store (nunca expiran solos).
- `--repo R`: solo los PRs y las sesiones de ese repo. `R` es el nombre del repo de GitHub, su `owner/repo` o el de la carpeta del
  proyecto (se resuelve igual en las dos consultas, con `resolve_repo_project`: equivale a `--project` con el proyecto de ese repo, y un
  `owner/repo` sin carpeta local es el proyecto `repo`; con `--refresh`, `--project` es el nombre con que se guardan sus PRs; sin él,
  `--repo` y `--project` que piden proyectos distintos son un error de uso, y un `--repo` que empieza con `-` también). El proyecto de una sesión (`repo#n` o `repo`) tiene que llamarse como el del PR guardado.

Un PR sin `Closes #n` se une al issue `N` de su rama si se llama `claude/N-…`, `feat/N-…` o similar (el respaldo; `--refresh` lo guarda en `pr_outcomes.issue`, así las dos consultas leen la misma unidad); sin rama de issue es su propia unidad. La regla de la rama es la de la atribución (`metrics.BRANCH`: `<prefijo>/N-…`, cualquier prefijo, sin el segmento extra de `claude/<tipo>/N-…`), y los PRs ya guardados la toman en el próximo `--refresh`. Un `owner/repo` sin carpeta local se compara solo por el nombre del repo. Tras actualizar, el store tiene que traer los PRs con `--refresh` (sin él `efficiency` no usa la red y avisa por stderr si no hay).

Un store anterior a la migración 7 guarda los PRs sin título ni reviews: `efficiency` avisa y los completa con `--refresh`.

Migraciones del store, en orden: 1 (eventos y fuentes), 2 (un solo formato de `occurred_at`), 3 (`attribution_links`), 4
(`model_prices`), 5 (`codex_reconciliation`), 6 (`insight_marks` y `pr_outcomes`, #110: solo agrega tablas) y 7 (#136: `pr_outcomes` con título, inicio, reviews y bloqueantes, y acepta PRs abiertos; la tabla se rehace y copia sus filas).

Tests: `tests/test_insights_store.sh`, `tests/test_insights_attribution.sh`, `tests/test_model_prices.sh`, `tests/test_insights_codex.sh`, `tests/test_insights_query.sh`, `tests/test_insights_readers.sh`, `tests/test_insights_efficiency.sh`, `tests/test_insights_compare.sh`, `tests/test_insights_unit.sh`.

## Dotfiles
- `dotfiles/ghostty/bk-day`: tema violeta pastel (modo day). `bk theme` apunta la línea `theme` de la config de Ghostty
  a ese archivo (day), a `Shades Of Purple` (night) o a los dos según macOS (auto), y recarga Ghostty con SIGUSR2.

## OpenCode (v2.3.2) + guardrails BK

El repo incluye integración local para OpenCode: `opencode.jsonc` + plugin `.opencode/plugins/bk-guardrails/`.
Reutiliza `scripts/agents/guardrails.py`, `lib/land.py hook` y `scripts/agents/task_events.py` (sin duplicar lógica).

- **Denegado por config**: `git push`, `git tag`, `gh release create`, `gh pr merge`, `bk say`, `bk approve`, `--no-verify`, `.env*`.
- **Falla cerrado**: si el guardrail no puede correr, el plugin frena el shell; un deny de `lib/land.py hook` frena la edición.
- **Pide confirmación**: `.github/**`, `package.json`, `gh workflow *`, los archivos del propio guardrail y los intérpretes (`bash`, `sh`, `python3`, `node`).
- **Límites**: con `opencode run --auto` se auto-aprueban asks no denegados; sin `--auto` en no interactivo se rechazan; en TUI el ask debe confirmarlo una persona. `BK_TASK_DIR` controla eventos de tarea; sin él no se escriben. No reemplaza `githooks/reference-transaction`.
- Detalle: `docs/agents/opencode.md`.

## Hook de estado (`hooks/agent_state.sh`)
Un hook de Claude Code anota el estado de cada sesión (trabajando, te espera, terminó, en segundo plano), su rol, modelo,
issue y terminal de Orca (`pane`) en `~/.cache/sketchybar/agents/<sesión>.json`; de ahí leen `bk ls`, `bk monitor` y
`bk s`. También escribe el `bk say` encolado cuando el agente termina el turno. La carpeta conserva el
nombre de cuando el estado era de la barra de Sketchybar, que ya no está: las sesiones vivas escriben ahí.

Va registrado en `~/.claude/settings.json` en `SessionStart`, `UserPromptSubmit`, `PreToolUse`, `PostToolUse`,
`PostToolUseFailure`, `PermissionRequest`, `Notification`, `SubagentStart`, `SubagentStop`, `Stop`, `StopFailure` y
`SessionEnd`: `{"type": "command", "command": "~/barrilete-workspace/hooks/agent_state.sh", "timeout": 5}`.
Una instalación de antes lo registra como `~/.config/sketchybar/plugins/agent_hook.sh` (con `~/.config/sketchybar`
enlazado a `dotfiles/sketchybar`); por eso queda el enlace versionado `dotfiles/sketchybar/plugins/agent_hook.sh`, que
apunta al hook. Al cambiar esa ruta en `settings.json` se pueden borrar el enlace y `~/.config/sketchybar`.

## Las épicas en Orca (`orca/plugins/bk-epicas`)

El panel **Épicas** de la barra lateral derecha de Orca es el plugin `orca/plugins/bk-epicas` (se instala
copiándolo a `~/.local/share/orca-plugins/bk-epicas`). Su worker le pide a `bk _epica --json` las épicas de los
workspaces locales de Orca. Orca no pone el número del issue en la carpeta ni en la rama de sus workspaces
(`~/orca/workspaces/<repo>/<nombre>`, `lautioliver/<slug>`), así que el worker le pasa, de cada uno, su issue vinculado
(`linkedIssue` de `orca worktree list --json`, como `#N`) y, por cada agente con sesión (`agents.list`, permiso
`agent:read`), una consulta con esa sesión. Un workspace sin issue (ni vinculado, ni en la rama, ni en su
conversación) no aporta épica: el panel muestra solo las de los chats que trabajan en un sub-issue. Cada sub-issue
lleva el color de su estado, en la barra y en la lista, con los colores de los temas de bk: hecho en verde (✓), con
agente en violeta (●), libre con solo el borde (○) y bloqueado en ámbar (⧗).

`bk _epica <carpeta> [rama] [texto] [terminal] [sesión]` (`lib/epica.py`; `bk _epica --json '[[carpeta, rama, texto,
terminal, sesión], …]'` para todos los chats en una llamada) saca el issue de la carpeta (un worktree `<repo>-wt/1152` o `<repo>-wt/1152-algo`), de
la conversación de Claude de esa terminal o de la `sesión` (el id de la conversación) que viene en la consulta (el último `<repo>-wt/N` o `prepare.sh N` en los comandos que corrió: un
chat abierto en el checkout principal implementa en un worktree sin mover su carpeta, y la rama del checkout
puede ser de otro chat), de la rama (`claude/1152-…`, `claude/<tipo>/1152-…`) o de un `#1152` en el nombre del
chat; el repo, del remoto `origin` (o del único remoto de GitHub). La épica es su padre en GitHub (puede estar en
otro repo) o el issue mismo si tiene sub-issues. De cada épica trae los sub-issues (`/sub_issues`, de cualquier
repo) y, de los abiertos, los issues abiertos que los bloquean (`/dependencies/blocked_by`), y en `dirs` dónde
lanzar los de cada repo: el checkout principal de sus chats, si no `~/<nombre del repo>`. A GitHub le pregunta una
vez por issue y por épica, en paralelo, y lo guarda cinco minutos en `~/.cache/bk/epica.json` y
`~/.cache/bk/epica-subs.json`. Sin red, lo último guardado.
