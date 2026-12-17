# Módulos — barrilete-workspace

> Dónde vive cada cosa en el código y qué es responsable de qué.

Cada archivo de `lib/` dice en su encabezado qué hace y cómo se usa; esta tabla los agrupa.

| Área | Archivos | Responsable de |
|---|---|---|
| Entrada | `bin/bk` | ayuda, despacho de comandos, lanzamiento de agentes |
| Orca | `lib/orca.sh` | terminales de Orca por agente (en el workspace de su worktree), por chat (en el principal del proyecto) y la terminal rápida (`bk term`), escribirles y leer su pantalla, y el registro de bk (`~/.cache/bk/orca/terminals.json`); épica #149 |
| Épicas | `lib/epica.py` (con `lib/kit_check.py`: dónde se puede lanzar y por qué no), `orca/plugins/bk-epicas` | `bk _epica` y el panel Épicas de Orca |
| Agentes y estado | `hooks/agent_state.sh`, `lib/agents.py`, `lib/gentle.py` | estado de cada sesión, quién es quién, glifos y colores |
| Tareas | `lib/tasks.py`, `lib/checkpoints.py` | tareas del kit (ADR-005), `bk done`, `bk approve`; lo que te espera |
| Seguir en otro chat | `lib/handoff.py`, `lib/context_hook.py` | formato del resumen; aviso de contexto alto |
| Entrar a main | `lib/land.py`, `githooks/reference-transaction`, `lib/checks.sh` | `bk land`, claims, hook que protege `main`, los checks |
| Ramas | `lib/branches.py`, `lib/changes.py`, `lib/clean.py`, `lib/sueltos.py` | ramas y worktrees que se pueden borrar, lo sin commitear, limpieza de restos, `TMPDIR` de cada agente y aviso de sueltos (#72) |
| Pantallas de terminal | `lib/sessions.py`, `lib/monitor.py`, `lib/palette.py`, `lib/new.py`, `lib/subwatch.py`, `lib/stats.py` (lee el store con `lib/insights.py`; si no se puede leer avisa y sale con 1, sin caché de reserva), `lib/song_ui.py` | `bk s`, `monitor`, `palette`, `new`, `sub`, `stats`, `song ui` |
| Modelos y cuentas | `lib/profiles.py`, `lib/models.py`, `lib/ask.py`, `lib/accounts.py`, `lib/ghapp.py` | perfiles, modelos por proveedor, `bk ask`, cuentas, GitHub App de los agentes |
| Uso y retroalimentación | `lib/usage.py` (lee el store con `lib/insights.py`; `bk tokens --json` en solo lectura y sin esperar, que dice null (N/D) y el motivo si no lo puede leer), `lib/metrics.py` (PRs de GitHub sin caché propia, desvíos y lecciones), `lib/insights_store.py`, `lib/insights.py` (consultas), `lib/insights_efficiency.py` (por PR), `lib/insights_codex.py`, `lib/insights_attribution.py`, `lib/prices.py`, `lib/learn.py`, `lib/deviations.py`, `lib/effect.py`, `bin/bk` (`bk bitacora`) | tokens y costo, store de consumo de Claude Code y Codex (`bk insights ingest`), consultas `bk insights summary|trend|breakdown|export|doctor`, marcas de cambios y comparación de períodos (`bk insights mark|marks|compare`), atribución a tareas (`bk insights attribute`), precios fechados (`model_prices`), `bk insights efficiency --unit pr` (alias `bk metrics`: consumo, rondas y desvíos por PR), desvíos y lecciones, efecto de las reglas, bitácora (se la pide a un chat) |
| Feedback de ruteo | `lib/routing_feedback.py`, `bin/bk` (`bk routing`) | eventos locales validados, resumen JSON de resultados por proveedor/modelo/rol y compactación a agregados mensuales a los 180 días |
| Arbitraje local | `lib/supervisor.py`, `bin/bk` (`bk supervisor`) | validación de planes, aprobación humana, reserva atómica de issues/PRs y slots, cola prioritaria, estado y transiciones de leases (`reconcile`: stale a los 5 min, liberación solo verificada); no lanza agentes y sin adaptador de harness ningún lease arranca; `lib/supervisor_agy.py` es el candidato del adaptador de Agy (#38), sin registrar: sin señal verificada de sesión principal no enlaza marcas y da `unknown` |
| Barandas | `lib/check_test_fns.py`, `lib/human_cli.py`, `scripts/agents/guardrails.py` | que un test no corra el `bk` real; impedir `bk say` y `bk approve` desde procesos de agentes |
| Varios | `lib/song.sh`, `lib/agent_sound.sh`, `dotfiles/` | radio, sonidos, tema de Ghostty |
| Tests | `tests/test_*.sh`, `tests/orca_fake.py`, `tests/orca_fake.sh` | un test por área; Orca falso |

### Marcas de sesión

`lib/harness_marks.py` lee las marcas de sesión en la ruta validada por cada harness. Exige claves exactas y rechaza enlaces y FIFO. Lo usan `lib/harness_claude_code.py` y `lib/supervisor_codex.py`. Las marcas de Claude Code las escribe `scripts/agents/session_mark.py` y `scripts/agents/implementer_guard.py` frena al subagente implementador (ambos hooks de `.claude/settings.json`). El adaptador de Codex devuelve `unknown` hasta verificar la evidencia que exige el ADR-003. Su registro en el supervisor queda pendiente de esa evidencia.
