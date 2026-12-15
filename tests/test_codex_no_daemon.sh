#!/usr/bin/env bash
# #85: bk abre Codex con --no-daemon. Codex 0.172 corre los hooks dentro de su daemon compartido (codex app-server
# --managed-daemon), con el entorno de la terminal desde la que arrancó el daemon: el hook de bk
# (hooks/codex_handoff.py) registraba la sesión en otra terminal y alt+h no la encontraba. Con --no-daemon el
# servidor corre dentro del proceso del chat y el hook ve su terminal. Acá se mira cada lugar desde donde bk abre
# Codex: el chat (Herdr y tmux), el chat nuevo de alt+h (Herdr y tmux), los agentes y el ayudante.
# Herdr, tmux y codex son falsos; HOME, el estado y los resúmenes viven en una carpeta temporal.
# shellcheck disable=SC2319,SC2016  # tap_check recibe $? de la aserción inmediata; las comillas simples son texto literal
set -u
exec </dev/null   # bk chat pregunta el proveedor si ve una terminal
HERE="$(cd "$(dirname "$0")" && pwd)"; ROOT="$(dirname "$HERE")"
# shellcheck disable=SC1091  # tap.sh se carga al correr
. "$ROOT/scripts/agents/tap.sh"
tap_begin "tests/test_codex_no_daemon.sh"
TMP=$(mktemp -d); TMP=$(cd "$TMP" && pwd -P)
# shellcheck disable=SC2016  # se expande al salir, no ahora
tap_at_exit 'rm -rf "$TMP"'
unset TMUX TMUX_PANE HC_TERMINAL_ID ORCA_TERMINAL_HANDLE BK_ACCOUNT BK_ACCOUNT_CLAUDE BK_ACCOUNT_CODEX CLAUDE_CONFIG_DIR CODEX_HOME \
      BK_PROJECT BK_WS_NAME BK_SESSION BK_CHAT_PROVIDER WS_CHAT_CMD WS_CHAT_PROVIDER WS_SESSION BK_ACCOUNTS_DIR \
      BK_TASK_DIR BK_HC BK_HERDR_APP HERDR_APP_HOME BK_HD_IDS_LOCK WORKTREE_LOCK_AGENT WORKTREE_LOCK_PID
export HOME="$TMP/home" XDG_STATE_HOME="$TMP/state" XDG_CACHE_HOME="$TMP/cache" XDG_CONFIG_HOME="$TMP/config" \
       BK_FORCE=1 BK_BOT=0 PYTHONPYCACHEPREFIX="$TMP/pycache" HD_FAKE="$TMP/hd" BK_HANDOFF_DIR="$TMP/handoff" \
       BK_HERDR_WAIT=1 BK_HERDR_OPEN="touch $TMP/opened" BK_AGENT_STATE_DIR="$TMP/agents"
mkdir -p "$HOME" "$TMP/fake" "$HD_FAKE" "$BK_HANDOFF_DIR" "$BK_AGENT_STATE_DIR"
printf '#!/bin/sh\nexec python3 "%s/herdr_fake.py" app "$@"\n' "$HERE" >"$TMP/fake/herdr-app"
printf '#!/bin/sh\nexec python3 "%s/herdr_fake.py" hc "$@"\n' "$HERE" >"$TMP/fake/hc"
# tmux falso: anota cada llamada (argumentos separados por tab), no hay sesiones y lo que crea es el pane %1
cat >"$TMP/fake/tmux" <<EOF
#!/bin/sh
printf '%s\t' "\$@" >>"$TMP/tmux.log"; printf '\n' >>"$TMP/tmux.log"
case "\$1" in
  has-session) exit 1 ;;
  new-session|new-window|split-window) echo %1 ;;
esac
exit 0
EOF
# codex falso: anota sus argumentos, uno por línea, y cada --help en help.log. Su --help ofrece --no-daemon salvo
# que exista codex-viejo (un Codex anterior, que no la conoce: bk no se la pasa, porque rechazaría el argumento y
# el chat no abriría); con codex-ayuda-larga, la ayuda sigue con 1 MB de texto (más que el buffer de una pipe).
# Al abrir corre el hook de bk (hooks/codex_handoff.py) como Codex 0.172: con --no-daemon, en su propio proceso y
# con su entorno; sin la opción, en el daemon compartido, con el entorno de la terminal que lo arrancó (w-daemon).
cat >"$TMP/fake/codex" <<EOF
#!/bin/sh
if [ "\$1" = --help ]; then
  echo help >>"$TMP/help.log"
  [ -e "$TMP/codex-viejo" ] || echo "      --no-daemon"
  # exec: el que escribe es el mismo proceso de codex, y si la pipe se cierra recibe SIGPIPE como el real
  [ -e "$TMP/codex-ayuda-larga" ] && exec head -c 1048576 /dev/zero
  exit 0
fi
printf '%s\n' "\$@" >"$TMP/codex.args"
ev='{"session_id": "cxnd", "hook_event_name": "SessionStart", "cwd": "/tmp"}'
case " \$* " in
  *" --no-daemon "*) printf '%s' "\$ev" | python3 "$ROOT/hooks/codex_handoff.py" ;;
  *) printf '%s' "\$ev" | HC_TERMINAL_ID=w-daemon TMUX_PANE= python3 "$ROOT/hooks/codex_handoff.py" ;;
esac
EOF
for b in claude gh open; do printf '#!/bin/sh\nexit 0\n' >"$TMP/fake/$b"; done
chmod +x "$TMP/fake"/*
export PATH="$TMP/fake:$PATH"
out=""; argv=""                         # los asigna tap_run

REPO="$TMP/proj"
tap_run out 0 git init -q -b main "$REPO"
tap_run out 0 git -C "$REPO" -c user.email=t@t -c user.name=t commit -q --allow-empty -m init
cd "$REPO" || exit 1

# un resumen de Codex listo para seguir (lo que deja alt+h): bk chat --desde cx85 abre el chat nuevo
printf '# Seguir desde cx85: prueba\n' >"$BK_HANDOFF_DIR/cx85.md"
printf '{"provider": "codex", "cwd": "%s", "account": "default", "session": "proj"}' "$REPO" >"$BK_HANDOFF_DIR/cx85.json"

# --- Herdr ---
export BK_BACKEND=herdr BK_CHAT_PROVIDER=codex
tap_run out 0 "$ROOT/bin/bk"
unset BK_CHAT_PROVIDER
tap_run argv 0 jq -c '.terms.t1.argv[-2:]' "$HD_FAKE/state.json"
[ "$argv" = '["codex","--no-daemon"]' ]
tap_check $? "herdr: bk con BK_CHAT_PROVIDER=codex abre el chat del proyecto con codex --no-daemon" "$argv"
tap_run out 0 "$ROOT/bin/bk" chat --proveedor codex
tap_run argv 0 jq -r '.terms | to_entries | last | .value.argv | join(" ")' "$HD_FAKE/state.json"
[[ "$argv" == *"bash -c codex --no-daemon" ]]
tap_check $? "herdr: bk chat --proveedor codex abre codex --no-daemon" "$argv"
tap_run out 0 "$ROOT/bin/bk" --dry-run chat --desde cx85
[[ "$out" == *'exec codex --no-daemon "$p" || exec codex --no-daemon'* ]]
tap_check $? "herdr: el chat nuevo de alt+h abre codex --no-daemon" "$out"

# un proveedor que no está en la lista no abre una terminal sin nada que correr: falla y lo dice. bk chat ya lo
# frenaba; bk solo, en un proyecto sin chat todavía, abría `env` sin comando y salía con 0
tap_run out 0 git init -q -b main "$TMP/otro"
tap_run out 0 git -C "$TMP/otro" -c user.email=t@t -c user.name=t commit -q --allow-empty -m init
n=$(jq '.terms | length' "$HD_FAKE/state.json")
cd "$TMP/otro" || exit 1
export BK_CHAT_PROVIDER=xyz
tap_run out 1 "$ROOT/bin/bk"
unset BK_CHAT_PROVIDER
cd "$REPO" || exit 1
tap_run argv 0 jq '.terms | length' "$HD_FAKE/state.json"
[ "$argv" = "$n" ] && [[ "$out" == *xyz* ]]
tap_check $? "herdr: BK_CHAT_PROVIDER=xyz falla sin abrir una terminal" "$out · terminales: $n → $argv"

# --- tmux ---
export BK_BACKEND=tmux
: >"$TMP/tmux.log"
export BK_CHAT_PROVIDER=codex
tap_run out 0 "$ROOT/bin/bk" chat
unset BK_CHAT_PROVIDER
tap_run argv 0 awk -F'\t' '$1 == "new-session" || $1 == "new-window" { print $(NF-1); exit }' "$TMP/tmux.log"
[ "$argv" = "codex --no-daemon; exec \$SHELL" ]
tap_check $? "tmux: bk chat con codex abre codex --no-daemon" "$argv"
tap_run out 0 "$ROOT/bin/bk" --dry-run chat --desde cx85
[[ "$out" == *'&& codex --no-daemon "$p" || codex --no-daemon'* ]]
tap_check $? "tmux: el chat nuevo de alt+h abre codex --no-daemon" "$out"

# --- agentes (bk run) y el ayudante ---
tap_run out 0 "$ROOT/bin/bk" _agent_cmd "" codex gpt-x "hacé algo"
[[ "$out" == "codex --no-daemon -m gpt-x "* ]]
tap_check $? "bk run: un agente codex abre codex --no-daemon" "$out"
HC_TERMINAL_ID=w-chat tap_run out 0 "$ROOT/bin/bk" _ayuda
tap_run argv 0 head -1 "$TMP/codex.args"
[ "$argv" = "--no-daemon" ]
tap_check $? "el ayudante abre codex --no-daemon" "$argv"
# lo que arregla #85: el hook de Codex registra la sesión en la terminal desde donde bk lo abrió, no en la del daemon
tap_run argv 0 jq -r '.pane' "$BK_AGENT_STATE_DIR/cxnd.json"
[ "$argv" = "w-chat" ]
tap_check $? "el hook de un codex que abre bk registra la terminal del chat, no la del daemon" "$argv"

# cada comando le pregunta a codex --help una sola vez, aunque lo abra en dos lugares (el resumen y el de respaldo)
: >"$TMP/help.log"
tap_run out 0 "$ROOT/bin/bk" --dry-run chat --desde cx85
tap_run argv 0 wc -l <"$TMP/help.log"
[ "$argv" -eq 1 ]
tap_check $? "tmux: el chat nuevo de alt+h mira codex --help una sola vez" "$argv"
: >"$TMP/help.log"
BK_BACKEND=herdr tap_run out 0 "$ROOT/bin/bk" --dry-run chat --desde cx85
tap_run argv 0 wc -l <"$TMP/help.log"
[ "$argv" -eq 1 ]
tap_check $? "herdr: el chat nuevo de alt+h mira codex --help una sola vez" "$argv"

# una ayuda más larga que el buffer de una pipe no hace perder la opción
: >"$TMP/codex-ayuda-larga"
tap_run out 0 "$ROOT/bin/bk" _agent_cmd "" codex gpt-x "hacé algo"
rm -f "$TMP/codex-ayuda-larga"
[[ "$out" == "codex --no-daemon -m gpt-x "* ]]
tap_check $? "con una ayuda de codex de 1 MB, el agente sigue abriendo codex --no-daemon" "${out:0:80}"

# --- un Codex anterior, sin --no-daemon: bk lo abre como antes ---
: >"$TMP/codex-viejo"; : >"$TMP/tmux.log"
export BK_CHAT_PROVIDER=codex
tap_run out 0 "$ROOT/bin/bk" chat
unset BK_CHAT_PROVIDER
tap_run argv 0 awk -F'\t' '$1 == "new-session" || $1 == "new-window" { print $(NF-1); exit }' "$TMP/tmux.log"
[ "$argv" = "codex; exec \$SHELL" ]
tap_check $? "codex sin --no-daemon: el chat abre codex sin la opción" "$argv"
tap_run out 0 "$ROOT/bin/bk" _agent_cmd "" codex gpt-x "hacé algo"
[[ "$out" == "codex -m gpt-x "* ]]
tap_check $? "codex sin --no-daemon: un agente abre codex sin la opción" "$out"

tap_done
