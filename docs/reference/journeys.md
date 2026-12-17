# Recorridos — barrilete-workspace

> Flujos de punta a punta, paso por paso, con los archivos que intervienen.

## Implementar un issue (`bk run <n>`)

1. `bin/bk` busca la raíz del proyecto (tiene que tener `scripts/agents/guardrails.py`).
2. `.claude/skills/orchestrate/routing.py` del proyecto elige el rol (`implementer` o `implementer-light`); `roles.yml`, el perfil (`lib/profiles.py`) y `.barrilete/roles.yml` dicen el provider y el modelo.
3. `.claude/skills/implement-issue/prepare.sh --worktree` asigna el issue y devuelve su worktree (`<repo>-wt/develop` o el de su épica, `<repo>-wt/<N>`; el ADR del kit sobre worktrees, barrilete-kit#375). Si lo tiene otro agente vivo, sale con 75 y `bk run` no lanza.
4. `lib/tasks.py create` crea la tarea `<n>-<rol>`; si ya hay una activa, no se lanza otro agente.
5. bk suelta el candado del worktree, abre la terminal `i<n>` en Orca, en el workspace de ese worktree (`lib/orca.sh`), y corre el agente con `BK_TASK_DIR`.
6. `hooks/agent_state.sh` anota su estado; los hooks del kit, los eventos de la tarea.
7. El agente abre el PR y cierra con `bk done pr <n>`: la tarea queda `completed` y se propone `pr<n>-reviewer`, que la persona lanza con `bk approve` desde una terminal humana separada.

## Entrar a main (`bk land --wait`)

1. Desde el worktree de la rama, con todo commiteado.
2. `lib/land.py` espera a las ramas activas que empezaron antes y comparten archivos (claims).
3. Con el mutex de `main`, rebasa sobre `main` y corre `lib/checks.sh` una vez.
4. Hace el fast-forward (el hook `githooks/reference-transaction` lo deja pasar) y anota la rama en `~/.cache/bk/landed.json`.
5. La rama y el worktree quedan: los borra `python3 lib/branches.py sweep`, a mano, cuando ya no corre nada ahí.

## Seguir en un chat nuevo (`bk handoff`)

1. `lib/context_hook.py` avisa al agente al cruzar el ámbar y el umbral de contexto (o la persona lo pide con `bk handoff [chat]`).
2. El agente escribe el resumen con el formato de `lib/handoff.py` en `~/.local/state/bk/handoffs/<session_id>.md`.
3. El hook ve el Write de ese archivo y corre `bk handoff --listo <sesión>`.
4. `bk chat --desde` abre el chat nuevo en la misma carpeta y con la misma cuenta, con el resumen como primer mensaje.
