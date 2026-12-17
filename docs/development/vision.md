# Visión — barrilete-workspace

> Qué es, qué hay y qué viene. Narrativa, no especificación.

## Qué es

Un workspace personal para trabajar con muchos agentes de Claude Code (y Codex) a la vez sobre los proyectos de [Barrilete Kit](https://github.com/lautioliver/barrilete-kit), sin perderles el rastro. Todo pasa por un comando, `bk`: lanzar un agente sobre un issue (`bk run`), revisar o corregir un PR (`bk review`, `bk fix`), planear y orquestar, ver quién trabaja y quién te espera, hablarle a un agente sin entrar a su terminal y seguir un chat largo en uno nuevo con un resumen.

El kit pone las reglas y las skills de los agentes (`implement-issue`, `review-pr`, `orchestrate`…); `bk` pone el lugar donde corren y la vista de todos juntos.

## Qué hay

- Un lugar donde viven los chats y los agentes: la app Orca, con un workspace por proyecto y por worktree y una terminal por agente.
- Un estado común para todas las vistas: el hook `hooks/agent_state.sh` anota qué hace cada sesión y de ahí leen `bk ls`, `bk monitor` y `bk s`, con los mismos glifos (`lib/gentle.py`).
- Tareas con estado y eventos para cada agente (ADR-005 del kit) y un cierre declarado (`bk done`).
- Lo que te espera en un solo lugar: `bk checkpoints` y `bk monitor`.
- Trabajo en paralelo sobre el propio repo: `main` protegido, una rama y un worktree por sesión y `bk land --wait` para entrar.
- Herramientas alrededor: cuentas de Claude y Codex (`bk account`), perfiles de modelos (`bk profile`), trabajos puntuales a otros modelos (`bk ask`), uso y costo (`bk tokens`, `bk stats`), retroalimentación de desvíos (`bk learn`) y radio (`bk song`).

## Qué viene

Pendiente: lo decide la persona. Lo que el repo muestra hoy: Orca es el único lugar de los chats y los agentes (tmux y Herdr salieron el 2026-12-16) y la épica #149 sigue abierta. Ver [roadmap](roadmap.md).
