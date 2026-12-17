# Superficies — barrilete-workspace

> Cada pantalla o URL pública: quién entra, con qué permiso, qué puede hacer.

No hay URLs ni usuarios: todo corre en la máquina de la persona, con sus permisos. Las superficies son el comando, las pantallas de terminal y el panel Épicas de Orca. La lista completa de comandos está en la ayuda de `bin/bk` (`bk --help`); acá no se repite.

| Superficie | Dónde | Qué se hace |
|---|---|---|
| `bk <comando>` | cualquier terminal | lanzar y manejar agentes, chats, cuentas, perfiles, tareas, `bk land` |
| Terminales de Orca | el workspace de cada proyecto o worktree | los chats y los agentes, uno por terminal |
| Pantallas de terminal (`curses`) | `bk s`, `bk monitor`, `bk palette`, `bk new`, `bk changes`, `bk stats`, `bk song ui` | elegir, mirar, lanzar |
| Panel Épicas | barra lateral derecha de Orca (`orca/plugins/bk-epicas`) | el avance de las épicas en las que trabajan los chats |
| Comandos internos | `bk _epica`, `bk _prs`, `bk _drain`, `bk _ended`, `bk _agent_cmd`, `bk _botenv` | solo los llaman el panel Épicas, los hooks y otros comandos de bk |

Lo que un agente no hace en nombre de la persona: `bk say` escribe como si fuera su teclado (responder un menú o aprobar un plan) y `bk approve` lanza una tarea propuesta. La persona los corre desde una terminal humana separada, fuera del chat o la sesión del agente; guardrails y CLI bloquean llamadas desde sesiones de agente.
