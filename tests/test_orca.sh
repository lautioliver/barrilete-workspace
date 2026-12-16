#!/usr/bin/env bash
# shellcheck disable=SC2319,SC2164,SC2016  # tap_at_exit expande al salir; "<condición>; tap_check $?" es el patrón de los tests (tap.sh); si cd falla, la trampa ERR de tap.sh corta la corrida
# El backend Orca (#151, lib/orca.sh): bk backend orca, y bk run, ls, go, stop y open con terminales de Orca.
# Aislado: HOME y estado en una carpeta temporal, un `orca` falso (tests/orca_fake.py) que guarda sus terminales en
# $OR_FAKE y anota cada llamada, y un prepare.sh falso (como tests/test_sueltos.sh). No abre Orca ni tmux.
set -u
HERE="$(cd "$(dirname "$0")" && pwd)"; ROOT="$(dirname "$HERE")"
# shellcheck disable=SC1091  # tap.sh se carga en tiempo de ejecución
. "$ROOT/scripts/agents/tap.sh"
tap_begin "tests/test_orca.sh"
TMP=$(cd "$(mktemp -d /tmp/bko.XXXXXX)" && pwd -P)
# el agents.py warm que bk run deja en segundo plano puede escribir en $TMP un momento después: se reintenta
tap_at_exit 'rm -rf "$TMP" 2>/dev/null || { sleep 2; rm -rf "$TMP"; }'
unset TMUX TMUX_PANE HC_TERMINAL_ID ORCA_TERMINAL_HANDLE BK_ACCOUNT BK_ACCOUNT_CLAUDE BK_TASK_DIR BK_PROJECT BK_TMP_ROOT TMPDIR GH_CONFIG_DIR
export BK_BACKEND=orca HOME="$TMP/h" XDG_STATE_HOME="$TMP/state" BK_FORCE=1 BK_BOT=0 BK_NO_WARM=1 OR_FAKE="$TMP/orca" \
       PYTHONPYCACHEPREFIX="$TMP/pycache"
mkdir -p "$HOME" "$TMP/fake" "$OR_FAKE"
printf '#!/bin/sh\nexec python3 "%s/orca_fake.py" "$@"\n' "$HERE" >"$TMP/fake/orca"
# tmux y gh que fallan y anotan: con el backend Orca, bk no tiene que llamar a tmux
for b in tmux gh; do printf '#!/bin/sh\necho "%s $*" >> "%s/otros.log"\nexit 4\n' "$b" "$TMP" >"$TMP/fake/$b"; done
chmod +x "$TMP/fake"/*; : >"$TMP/otros.log"
# shellcheck disable=SC2329  # log se usa en las descripciones, dentro de $(…)
log() { cat "$OR_FAKE/log"; }
# cnt <prefijo>: cuántas llamadas a orca empiezan así; first <prefijo>: la primera (sin grep, que sale con 1 sin nada)
cnt() { awk -v p="$1" 'index($0, p) == 1 {c++} END {print c + 0}' "$OR_FAKE/log"; }
first() { awk -v p="$1" 'index($0, p) == 1 {print; exit}' "$OR_FAKE/log"; }
REG="$HOME/.cache/bk/orca/terminals.json"
: >"$OR_FAKE/log"; mkdir -p "${REG%/*}"; echo '{}' >"$REG"   # el registro ya existe (vacío): bk lo completa
out=""

# Un proyecto con el kit mínimo y prepare.sh falso: el worktree del issue 7 es $WT (un git worktree de verdad, como el del kit)
REPO="$TMP/proj"; WT="$TMP/proj-wt/7"
tap_run out 0 git init -q -b main "$REPO"
tap_run out 0 git init -q --bare "$TMP/origin.git"
tap_run out 0 git -C "$REPO" remote add origin "$TMP/origin.git"
mkdir -p "$REPO/scripts/agents" "$REPO/.claude/skills/implement-issue"; : >"$REPO/scripts/agents/guardrails.py"
cat >"$REPO/.claude/skills/implement-issue/prepare.sh" <<EOF
#!/bin/sh
[ -d "$WT" ] || git -C "$REPO" worktree add -q -b wt7 "$WT"; echo "Worktree: $WT"
EOF
printf '#!/bin/sh\necho released\n' >"$REPO/scripts/agents/worktree-lock.sh"
chmod +x "$REPO/.claude/skills/implement-issue/prepare.sh" "$REPO/scripts/agents/worktree-lock.sh"
tap_run out 0 git -C "$REPO" add -A
tap_run out 0 git -C "$REPO" -c user.email=t@t -c user.name=t commit -q -m init

# Todo corre desde el proyecto de prueba: bk run usa el prepare.sh de la carpeta donde se corre, nunca el de este repo
cd "$REPO"

# --- bk backend --- (la config empieza en tmux: así siempre hay archivo que leer)
mkdir -p "$HOME/.config/bk"; echo tmux >"$HOME/.config/bk/backend"
tap_run out 0 env -u BK_BACKEND PATH="$TMP/fake:$PATH" "$ROOT/bin/bk" backend orca
got=$(cat "$HOME/.config/bk/backend")
[ "$got" = orca ]; tap_check $? "backend orca: queda en ~/.config/bk/backend" "$got: $out"
tap_run out 0 env -u BK_BACKEND PATH="$TMP/fake:$PATH" "$ROOT/bin/bk" backend
[ "$out" = orca ]; tap_check $? "backend: muestra orca desde la config" "$out"

# --- bk run --dry-run: no llama a Orca ---
tap_run out 0 env PATH="$TMP/fake:$PATH" "$ROOT/bin/bk" --dry-run run 7 --role implementer
n=$(cnt "terminal create")
[ "$n" = 0 ]; tap_check $? "run --dry-run: no le pide nada a Orca" "$n creates"

# --- bk run: una terminal de Orca en el worktree del issue ---
tap_run out 0 env PATH="$TMP/fake:$PATH" "$ROOT/bin/bk" run 7 --role implementer
create=$(first "terminal create")
[[ "$create" == "terminal create --worktree path:$WT --title i7 "* ]]; tap_check $? "run: crea la terminal en el worktree del issue con el título i7" "$create | $out"
[[ "$create" == *"BARRILETE_ROLE=implementer"* ]]; tap_check $? "run: la terminal arranca con el rol del agente" "$create"
[[ "$create" == *"/implement-issue 7"* ]]; tap_check $? "run: la terminal corre /implement-issue 7" "$create"
set_line=$(first "worktree set")
[ "$set_line" = "worktree set --worktree path:$WT --issue 7 --parent-worktree path:$REPO --json" ]; tap_check $? "run: vincula el worktree al issue y lo cuelga del principal" "$set_line"
H=$(jq -r 'to_entries[] | select(.value.win == "i7") | .key' "$REG")
[ "$H" = term_1 ]; tap_check $? "run: anota la terminal en el registro de bk" "$(cat "$REG")"
kind=$(jq -r --arg h "$H" '.[$h] | "\(.kind) \(.project) \(.role) \(.ref)"' "$REG")
[ "$kind" = "agent proj implementer #7" ]; tap_check $? "run: el registro dice tipo, proyecto, rol y ref" "$kind"
n=$(awk 'END {print NR}' "$TMP/otros.log")
[ "$n" = 0 ]; tap_check $? "run: no llama a tmux ni a gh" "$(cat "$TMP/otros.log")"

# --- bk ls ---
tap_run out 0 env PATH="$TMP/fake:$PATH" "$ROOT/bin/bk" ls
[[ "$out" == *i7*proj*implementer* ]]; tap_check $? "ls: lista al agente de Orca con su proyecto y rol" "$out"

# --- bk go ---
tap_run out 0 env PATH="$TMP/fake:$PATH" "$ROOT/bin/bk" go i7
n=$(cnt "terminal focus --terminal term_1")
[ "$n" = 1 ]; tap_check $? "go: muestra la terminal del agente" "$(log | tail -2)"

# --- bk open ---
tap_run out 0 env PATH="$TMP/fake:$PATH" "$ROOT/bin/bk" open "$REPO"
n=$(cnt "worktree activate --worktree path:$REPO")
[ "$n" = 1 ]; tap_check $? "open: muestra el workspace del proyecto en Orca" "$(log | tail -2) | $out"

# --- bk stop ---
tap_run out 0 env PATH="$TMP/fake:$PATH" "$ROOT/bin/bk" stop i7
n=$(cnt "terminal close --terminal term_1")
[ "$n" = 1 ]; tap_check $? "stop: cierra la terminal del agente" "$(log | tail -2) | $out"
left=$(jq -r 'keys | length' "$REG")
[ "$left" = 0 ]; tap_check $? "stop: lo saca del registro" "$(cat "$REG")"

# --- una terminal del registro que Orca ya cerró no aparece ---
tap_run out 0 env PATH="$TMP/fake:$PATH" "$ROOT/bin/bk" run 7 --role implementer
echo '{"n": 9, "terminals": []}' >"$OR_FAKE/state.json"   # Orca cerró todas sus terminales (la de i7 también)
tap_run out 0 env PATH="$TMP/fake:$PATH" "$ROOT/bin/bk" ls
[[ "$out" != *i7* ]]; tap_check $? "ls: no muestra una terminal que Orca ya cerró" "$out"

# --- bk stop no cierra una terminal de Orca que bk no lanzó ---
echo '{"n": 20, "terminals": [{"handle": "term_20", "title": "i9", "worktreePath": "/x", "command": ""}]}' >"$OR_FAKE/state.json"
tap_run out 1 env PATH="$TMP/fake:$PATH" "$ROOT/bin/bk" stop i9
n=$(cnt "terminal close --terminal term_20")
[ "$n" = 0 ]; tap_check $? "stop: una terminal que no está en el registro de bk no se cierra" "$out"

# --- si Orca no conoce el worktree, el agente se abre en el workspace del proyecto (con cd al worktree) ---
# (sin las tareas de antes: la del primer i7 sigue in_progress porque su terminal se cerró por fuera de bk)
rm -rf "$XDG_STATE_HOME/bk/tasks"; echo '{}' >"$REG"
echo '{"n": 30, "terminals": []}' >"$OR_FAKE/state.json"; : >"$OR_FAKE/log"; echo "$WT" >"$OR_FAKE/reject"
tap_run out 0 env PATH="$TMP/fake:$PATH" "$ROOT/bin/bk" run 7 --role implementer
second=$(awk 'index($0, "terminal create") == 1 {c++; if (c == 2) {print; exit}}' "$OR_FAKE/log")
[[ "$second" == "terminal create --worktree path:$REPO --title i7 --command cd '$WT' && "* ]]; tap_check $? "run: si Orca no conoce el worktree, lo abre en el del proyecto con cd al worktree" "$second | $out"
H=$(jq -r 'to_entries[] | select(.value.win == "i7") | .key' "$REG")
[ "$H" = term_31 ]; tap_check $? "run: la terminal del respaldo queda en el registro" "$(cat "$REG")"

# --- revisión de #151 ---
: >"$OR_FAKE/log"; rm -rf "$XDG_STATE_HOME/bk/tasks" "$OR_FAKE/reject"; echo '{}' >"$REG"
echo '{"n": 40, "terminals": []}' >"$OR_FAKE/state.json"
tap_run out 0 env PATH="$TMP/fake:$PATH" "$ROOT/bin/bk" run 7 --role implementer
create=$(first "terminal create")
[[ "$create" == *" --keep-open"* ]]; tap_check $? "run: la terminal sigue abierta aunque se cierre la de quien lanzó (--keep-open)" "$create"

# el hook de estado de una sesión en Orca: su pane es la terminal de Orca, y borra el pre-registro de bk run
STATE="$HOME/.cache/sketchybar/agents"
pre=$(jq -r '.pane // ""' "$STATE/bk-i7.json")
[ "$pre" = term_41 ]; tap_check $? "run: el pre-registro anota la terminal de Orca como pane" "$pre"
tap_run out 0 env -u TMUX_PANE -u HC_TERMINAL_ID ORCA_TERMINAL_HANDLE=term_41 BK_NAMES_OFF=1 bash "$ROOT/hooks/agent_state.sh" \
  <<<"{\"session_id\": \"s41\", \"hook_event_name\": \"SessionStart\", \"cwd\": \"$WT\"}"
pane=$(jq -r '.pane // ""' "$STATE/s41.json")
[ "$pane" = term_41 ]; tap_check $? "hook: una sesión en Orca anota su terminal como pane" "$pane | $out"
n=$(find "$STATE" -name 'bk-i7.json' | awk 'END {print NR}')
[ "$n" = 0 ]; tap_check $? "hook: la sesión en Orca borra el pre-registro de bk run" "$(ls "$STATE")"

# una entrada del registro cuyo worktree no es el de la terminal viva con ese handle no es de bk (handle reusado)
echo '{"term_50": {"kind": "agent", "win": "i8", "project": "proj", "role": "implementer", "ref": "#8", "account": "", "dir": "/a", "wt": "/a", "ts": 1}}' >"$REG"
echo '{"n": 50, "terminals": [{"handle": "term_50", "title": "mía", "worktreePath": "/b", "command": ""}]}' >"$OR_FAKE/state.json"
tap_run out 0 env PATH="$TMP/fake:$PATH" "$ROOT/bin/bk" ls
[[ "$out" != *i8* ]]; tap_check $? "ls: un handle que ahora es de otra terminal (otro worktree) no es el agente" "$out"

# lanzar limpia del registro las terminales que Orca ya cerró
echo '{"term_60": {"kind": "agent", "win": "i9", "project": "proj", "role": "implementer", "ref": "#9", "account": "", "dir": "/a", "wt": "/a", "ts": 1}}' >"$REG"
echo '{"n": 60, "terminals": []}' >"$OR_FAKE/state.json"; rm -rf "$XDG_STATE_HOME/bk/tasks"
tap_run out 0 env PATH="$TMP/fake:$PATH" "$ROOT/bin/bk" run 7 --role implementer
keys=$(jq -r 'keys | join(",")' "$REG")
[ "$keys" = term_61 ]; tap_check $? "run: el registro pierde las terminales que Orca ya cerró" "$keys"

# bk fix de un PR cuya rama no es de un issue: el workspace no se vincula al número del PR como si fuera un issue
tap_run out 0 git -C "$REPO" worktree add -q -b feat/foo "$TMP/proj-wt/foo"
printf '#!/bin/sh\necho "gh $*" >> "%s/otros.log"\ncase "$*" in "pr view 240"*) echo feat/foo ;; *) exit 4 ;; esac\n' "$TMP" >"$TMP/fake/gh"
: >"$OR_FAKE/log"
tap_run out 0 env PATH="$TMP/fake:$PATH" "$ROOT/bin/bk" fix 240 "arreglá algo"
set_line=$(first "worktree set")
[[ "$set_line" != *"--issue"* ]]; tap_check $? "fix: un PR sin issue no vincula el workspace a su número" "$set_line | $out"

# el candado del registro: el de otro bk vivo no se pisa ni se borra (bk run no lanza); uno viejo, de un bk que murió, sí
: >"$OR_FAKE/log"; echo '{}' >"$REG"; echo '{"n": 70, "terminals": []}' >"$OR_FAKE/state.json"; rm -rf "$XDG_STATE_HOME/bk/tasks"
mkdir "$REG.lock"
tap_run out 1 env PATH="$TMP/fake:$PATH" "$ROOT/bin/bk" run 7 --role implementer
[ -d "$REG.lock" ]; tap_check $? "registro: el candado de otro bk vivo no se borra" "$out"
keys=$(jq -r 'keys | join(",")' "$REG")
[ -z "$keys" ]; tap_check $? "registro: sin el candado no se escribe" "$keys"
n=$(cnt "terminal close --terminal term_71")
[ "$n" = 1 ]; tap_check $? "run: si no pudo anotarla, cierra la terminal que abrió" "$(log)"
touch -t 202001010000 "$REG.lock"; rm -rf "$XDG_STATE_HOME/bk/tasks"
tap_run out 0 env PATH="$TMP/fake:$PATH" "$ROOT/bin/bk" run 7 --role implementer
keys=$(jq -r 'keys | join(",")' "$REG")
[ "$keys" = term_72 ]; tap_check $? "registro: un candado viejo (de un bk que murió) se saca" "$keys | $out"

# la pantalla de una terminal: las líneas de .tail, como las devuelve la CLI de Orca (no hay un campo text)
echo '{"n": 80, "terminals": [{"handle": "term_80", "title": "i8", "worktreePath": "/a", "command": ""}]}' >"$OR_FAKE/state.json"
printf 'hola\nchau\n' >"$OR_FAKE/screen-term_80"; : >"$OR_FAKE/log"
# shellcheck source=lib/orca.sh
out=$(BK_ORCA="$TMP/fake/orca"; . "$ROOT/lib/orca.sh"; or_screen term_80)
[ "$out" = $'hola\nchau' ]; tap_check $? "pantalla: or_screen devuelve las líneas de la terminal" "$out"
read_line=$(first "terminal read")
[[ "$read_line" == *" --screen"* ]]; tap_check $? "pantalla: pide lo que se ve (--screen), no lo acumulado" "$read_line"

# --- segunda revisión de #151 (PR #158) ---
# si Orca no responde, bk ls lo dice: no es lo mismo que no tener agentes
echo '{"term_90": {"kind": "agent", "win": "i9", "project": "proj", "role": "implementer", "ref": "#9", "account": "", "dir": "/a", "wt": "/a", "ts": 1}}' >"$REG"
echo '{"n": 90, "terminals": [{"handle": "term_90", "title": "i9", "worktreePath": "/a", "command": ""}]}' >"$OR_FAKE/state.json"
echo siempre >"$OR_FAKE/list-falla"
tap_run out 0 env PATH="$TMP/fake:$PATH" "$ROOT/bin/bk" ls
[[ "$out" == *"Orca no responde"* && "$out" != *"sin agentes"* ]]; tap_check $? "ls: si Orca no responde lo dice, en vez de 'sin agentes'" "$out"
rm -f "$OR_FAKE/list-falla"

# una terminal huérfana de Orca sigue viva: worktreePath viene vacío y la ruta está en worktreeId
echo '{"n": 90, "terminals": [{"handle": "term_90", "title": null, "orphaned": true, "worktreePath": "", "worktreeId": "b108::/a"}]}' >"$OR_FAKE/state.json"
tap_run out 0 env PATH="$TMP/fake:$PATH" "$ROOT/bin/bk" ls
[[ "$out" == *i9* ]]; tap_check $? "ls: una terminal huérfana de Orca (worktreePath vacío) sigue siendo el agente" "$out"

# bk clean mira los panes de tmux: el estado de un agente de Orca no es de un pane cerrado
echo '{"pane": "term_90"}' >"$STATE/s90.json"; echo '{"pane": "%9"}' >"$STATE/s9.json"
printf '#!/bin/sh\necho "%%1"\n' >"$TMP/fake/tmux"
tap_run out 0 env PATH="$TMP/fake:$PATH" "$ROOT/bin/bk" clean
[[ "$out" != *s90.json* ]]; tap_check $? "clean: no da por cerrada la terminal de un agente de Orca" "$out"
[[ "$out" == *s9.json* ]]; tap_check $? "clean: el estado de un pane de tmux cerrado se sigue mostrando" "$out"

# Orca puede tener ocultos los worktrees que no creó: el agente no sale en la barra ni en el panel Épicas. bk lo dice
# y da el comando; no cambia la preferencia
lanzar_limpio() { : >"$OR_FAKE/log"; echo '{}' >"$REG"; echo '{"n": 85, "terminals": []}' >"$OR_FAKE/state.json"; rm -rf "$XDG_STATE_HOME/bk/tasks"; }
lanzar_limpio; echo hide >"$OR_FAKE/visibilidad"
tap_run out 0 env PATH="$TMP/fake:$PATH" "$ROOT/bin/bk" run 7 --role implementer
[[ "$out" == *"orca repo set --repo 'path:$REPO' --external-worktree-visibility show"* ]]; tap_check $? "run: si Orca oculta los worktrees de bk, avisa con el comando para mostrarlos" "$out"
n=$(cnt "repo set")
[ "$n" = 0 ]; tap_check $? "run: no cambia la preferencia de Orca" "$(log)"
lanzar_limpio; rm -f "$OR_FAKE/visibilidad"
tap_run out 0 env PATH="$TMP/fake:$PATH" "$ROOT/bin/bk" run 7 --role implementer
[[ "$out" != *"external-worktree-visibility"* ]]; tap_check $? "run: si Orca los muestra, no avisa" "$out"
echo '{"term_90": {"kind": "agent", "win": "i9", "project": "proj", "role": "implementer", "ref": "#9", "account": "", "dir": "/a", "wt": "/a", "ts": 1}}' >"$REG"

# (sin rojo propio: esperan que bk salga con 1, o dependen de que el registro se haya escrito)
# sin respuesta de Orca no se lanza: no se sabe si ese agente ya está abierto
: >"$OR_FAKE/log"; rm -rf "$XDG_STATE_HOME/bk/tasks"; echo siempre >"$OR_FAKE/list-falla"
tap_run out 1 env PATH="$TMP/fake:$PATH" "$ROOT/bin/bk" run 7 --role implementer
n=$(cnt "terminal create")
[ "$n" = 0 ]; tap_check $? "run: si Orca no responde no abre otra terminal" "$(log) | $out"
[[ "$out" == *"Orca no responde"* ]]; tap_check $? "run: si Orca no responde lo dice" "$out"
tap_run out 1 env PATH="$TMP/fake:$PATH" "$ROOT/bin/bk" stop i9
[[ "$out" == *"Orca no responde"* && "$out" != *"ningún agente"* ]]; tap_check $? "stop: si Orca no responde lo dice, en vez de 'ningún agente'" "$out"

# Orca deja de responder justo después de crear la terminal: se anota igual, y no se pierde ningún agente del registro
echo '{"n": 90, "terminals": [{"handle": "term_90", "title": "i9", "worktreePath": "/a", "command": ""}]}' >"$OR_FAKE/state.json"
rm -rf "$XDG_STATE_HOME/bk/tasks"; echo tras-create >"$OR_FAKE/list-falla"
tap_run out 0 env PATH="$TMP/fake:$PATH" "$ROOT/bin/bk" run 7 --role implementer
keys=$(jq -r 'keys | join(",")' "$REG")
[ "$keys" = term_90,term_91 ]; tap_check $? "registro: si Orca no responde, no se saca a ningún agente" "$keys | $out"
rm -f "$OR_FAKE/list-falla"

# el registro guarda la carpeta como la escribe Orca, no como se la pasó bk
echo '{}' >"$REG"; echo '{"n": 95, "terminals": [{"handle": "term_95", "title": "i5", "worktreePath": "/real/5", "command": ""}]}' >"$OR_FAKE/state.json"
# shellcheck source=lib/orca.sh
out=$(BK_ORCA="$TMP/fake/orca"; . "$ROOT/lib/orca.sh"; or_reg_add term_95 agent i5 proj implementer "#5" "" /link/5 /link/5; or_agents)
[[ "$out" == i5* ]]; tap_check $? "registro: si Orca escribe la carpeta de otra forma, el agente sigue siendo suyo" "$out | $(cat "$REG")"

# bk run: el respaldo de otro workspace es solo para chats sueltos; un agente falla con el error de Orca
rm -rf "$XDG_STATE_HOME/bk/tasks"; echo '{}' >"$REG"; : >"$OR_FAKE/log"
printf '%s\n' "$WT" "$REPO" >"$OR_FAKE/reject"; echo '[{"path": "/otro/ws", "displayName": "otro"}]' >"$OR_FAKE/worktrees.json"
tap_run out 1 env PATH="$TMP/fake:$PATH" "$ROOT/bin/bk" run 7 --role implementer
n=$(cnt "terminal create --worktree path:/otro/ws")
[ "$n" = 0 ]; tap_check $? "run: si Orca no conoce ni el worktree ni el proyecto, no abre al agente en otro workspace" "$n | $(log) | $out"
[[ "$out" == *"no creó la terminal"* ]]; tap_check $? "run: si Orca no crea la terminal, sale el error de Orca" "$out"
rm -f "$OR_FAKE/reject" "$OR_FAKE/worktrees.json"

tap_done
