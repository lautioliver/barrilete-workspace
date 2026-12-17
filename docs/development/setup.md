# Setup — barrilete-workspace

> Cómo levantar el proyecto en local: variables de entorno, servicios, troubleshooting.

## Instalar

```bash
git clone https://github.com/lautioliver/barrilete-workspace.git ~/barrilete-workspace
ln -sf ~/barrilete-workspace/bin/bk ~/.local/bin/bk
brew install mpv
git -C ~/barrilete-workspace config core.hooksPath githooks   # protege main (solo entra con bk land)
```

Además hacen falta `python3` (solo biblioteca estándar), `git`, `gh` autenticado (`gh auth status`) para issues y PRs, `claude` (Claude Code), la app Orca con su CLI (`orca`) en el PATH y, para algunos tests, `node`. Los hooks de Claude Code (`hooks/agent_state.sh`, `lib/context_hook.py`) se registran a mano en `~/.claude/settings.json`: el [README](../../README.md) dice en qué eventos.

Los comandos de agentes (`bk run`, `review`, `fix`…) se corren dentro de un proyecto Barrilete (uno que tenga `scripts/agents/guardrails.py`).

## Trabajar en el repo

```bash
git worktree add -b <rama> ../barrilete-workspace-wt/<rama> main
cd ../barrilete-workspace-wt/<rama>
bash lib/checks.sh          # todo: sintaxis de bash, py_compile, check_test_fns y tests/test_*.sh
bash tests/test_orca.sh     # un test solo
bk land --wait              # con todo commiteado: entra a main
```

`lib/checks.sh` corre los tests con un `orca` que falla primero en el PATH: un test que llama al Orca real cuenta como fallido (abriría o cerraría terminales de verdad, #150). Los que necesitan Orca cargan el falso, `tests/orca_fake.py`, con `. tests/orca_fake.sh; orca_fake <carpeta>`. También saca `ORCA_TERMINAL_HANDLE`, `BK_ORCA` y `BK_ORCA_REG`: si no, el hook de estado tomaría la terminal de quien corre los checks.

## Variables de entorno

| Variable | Qué hace |
|---|---|
| `BK_ORCA`, `BK_ORCA_REG` | la CLI de Orca (`orca` si no) y el registro de terminales de bk (`~/.cache/bk/orca/terminals.json` si no) |
| `BK_MAIN_OK=1` | salida de emergencia del hook que protege `main` (traer `main` desde GitHub con `git merge --ff-only origin/main` no la necesita) |

## Problemas conocidos

- `bk land --help` no muestra ayuda: corre el land. El uso está en `bin/bk`.
