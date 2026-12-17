# Arquitectura implementada — barrilete-workspace

> Lo que corre hoy. Si otro documento dice otra cosa, gana este (y el código).

## Piezas

- **`bin/bk`** (bash): el punto de entrada. Tiene la ayuda (`usage`), despacha cada comando y lanza a los agentes. Los comandos con `_` delante (`bk _epica`, `_prs`, `_drain`, `_ended`…) son internos: los llaman el panel Épicas, los hooks y otros comandos de bk.
- **Orca** (`lib/orca.sh`): los chats y los agentes son terminales de la app Orca, que bk maneja con la CLI `orca`: cada agente en el workspace de su worktree, los chats en el workspace principal del proyecto, y un registro propio en `~/.cache/bk/orca/terminals.json`, porque Orca no deja etiquetar terminales (épica #149).
- **`lib/*.py`** (Python, biblioteca estándar): cada comando con lógica o pantalla tiene su módulo (ver [módulos](../reference/modules.md)). Las pantallas de terminal son `curses`.
- **Feedback de ruteo** (`lib/routing_feedback.py`): `bk routing` valida eventos de despacho/resultados y guarda JSONL local bajo `${XDG_STATE_HOME:-~/.local/state}/bk/routing/` bajo un `flock`; a los 180 días compacta cada tarea en `aggregates.json` (mensual, sin IDs) y borra sus líneas; su resumen no se envía al proveedor. El bus/los leases propuestos por ADR-003 tienen otro directorio (`bk/supervisor/`).
- **Arbitraje local** (`lib/supervisor.py`): `bk supervisor` valida planes y reserva issues/PRs y slots de forma atómica antes de cualquier lanzamiento. Lleva un lease por asignación (`reserved → running → stale → completed|released`) y `reconcile` marca `stale` sin heartbeat por 5 min (un heartbeat verificado de la misma identidad lo devuelve a `running`) y libera solo con salida verificada de proceso y sesión; sin adaptador de harness registrado ningún lease arranca, y no lanza procesos; el store de planes y eventos queda en `${XDG_STATE_HOME:-~/.local/state}/bk/supervisor/`.
- **`orca/plugins/bk-epicas`**: el panel Épicas de Orca. Su worker le pide los datos a `bk _epica --json` (`lib/epica.py`).
- **Hooks**: `hooks/agent_state.sh` (estado de cada sesión de Claude Code), `hooks/codex_handoff.py` (registro de sesiones Codex y cierre de handoff), `scripts/agents/cursor_state.py` (estado de Cursor Agent), `lib/context_hook.py` (aviso de contexto alto), los del kit (`scripts/agents/guardrails.py`, `task_events.py`) y los de la supervisión local en Claude Code (`scripts/agents/session_mark.py`, marca de sesión; `scripts/agents/implementer_guard.py`, freno del subagente implementador). `githooks/reference-transaction` rechaza cualquier cambio de `main` que no venga de `bk land`, salvo el avance exacto (fast-forward) a `refs/remotes/origin/main`.
- **OpenCode**: `opencode.jsonc` declara permisos nativos (deny/ask) y registra `.opencode/plugins/bk-guardrails/`. El plugin adapta `permission.evaluate`, `shell.create.before` y `tool.execute.before/after` a los scripts BK existentes; no duplica política.

## Cómo fluye el estado

1. Claude Code y Cursor Agent disparan sus hooks de ciclo de vida.
2. `hooks/agent_state.sh` y `scripts/agents/cursor_state.py` escriben en `~/.cache/sketchybar/agents/<sesión>.json`: estado, rol, modelo, issue y pane (la terminal de Orca, `ORCA_TERMINAL_HANDLE`).
3. `lib/agents.py` lee esos archivos y los cruza con las terminales vivas de Orca y el registro de bk; de ahí leen `bk ls`, `bk monitor` y `bk s`.
4. Los glifos y colores de cada estado salen de `gentle.STATES` (`lib/gentle.py`).

## Cómo se lanza un agente (`bk run <issue>`)

`routing.py` del kit (`.claude/skills/orchestrate/`) elige el rol, `prepare.sh --worktree` asigna el issue y devuelve su worktree (develop/ o el de la épica; bk no calcula la ruta; `bk fix` también lo pide ahí), `lib/tasks.py` crea la tarea (`~/.local/state/bk/tasks/<proyecto>/<id>/`) y bk abre una terminal de Orca en ese worktree con `claude`, el rol y `BK_TASK_DIR` en el entorno. El agente cierra con `bk done`. Detalle en [recorridos](../reference/journeys.md).

## Estado en disco

Sin base de datos. Ver [dominio y datos](../reference/domain.md).

## Tests

`tests/test_*.sh`: bash con salida TAP propia (`ok N - …`). Apuntan todo a carpetas temporales y usan un Orca falso (`tests/orca_fake.py`). `lib/checks.sh` corre la sintaxis de bash, `py_compile`, `lib/check_test_fns.py` y todos los tests; un test que llama al Orca real cuenta como fallido (#150). Es lo que corre `bk land`.
