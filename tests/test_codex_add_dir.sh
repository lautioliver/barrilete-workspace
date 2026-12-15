#!/usr/bin/env bash
# #90: bk abre Codex con --add-dir <carpeta de resúmenes>. alt+h le pide a Codex que guarde el resumen en
# ~/.local/state/bk/handoffs (lib/handoff.py dir), fuera de su sandbox: sin la opción, Codex frena a pedir permiso y
# el chat nuevo no abre hasta que la persona lo aprueba. Solo esa carpeta, y solo si el --help de Codex la ofrece.
# Herdr, tmux y codex son falsos; HOME, el estado y los resúmenes viven en una carpeta temporal.
# shellcheck disable=SC2319,SC2016  # tap_check recibe $? de la aserción inmediata; las comillas simples son texto literal
set -u
exec </dev/null   # bk chat pregunta el proveedor si ve una terminal
HERE="$(cd "$(dirname "$0")" && pwd)"; ROOT="$(dirname "$HERE")"
# shellcheck disable=SC1091  # tap.sh se carga al correr
. "$ROOT/scripts/agents/tap.sh"
tap_begin "tests/test_codex_add_dir.sh"
TMP=$(mktemp -d); TMP=$(cd "$TMP" && pwd -P)
# shellcheck disable=SC2016  # se expande al salir, no ahora
tap_at_exit 'rm -rf "$TMP"'
unset TMUX TMUX_PANE HC_TERMINAL_ID ORCA_TERMINAL_HANDLE BK_ACCOUNT BK_ACCOUNT_CLAUDE BK_ACCOUNT_CODEX CLAUDE_CONFIG_DIR CODEX_HOME \
      BK_PROJECT BK_WS_NAME BK_SESSION BK_CHAT_PROVIDER WS_CHAT_CMD WS_CHAT_PROVIDER WS_SESSION BK_ACCOUNTS_DIR \
      BK_TASK_DIR BK_HC BK_HERDR_APP HERDR_APP_HOME BK_HD_IDS_LOCK WORKTREE_LOCK_AGENT WORKTREE_LOCK_PID
H="$TMP/state/handoffs"   # la carpeta de resúmenes de la prueba: todavía no existe
export HOME="$TMP/home" XDG_STATE_HOME="$TMP/state" XDG_CACHE_HOME="$TMP/cache" XDG_CONFIG_HOME="$TMP/config" \
       BK_FORCE=1 BK_BOT=0 PYTHONPYCACHEPREFIX="$TMP/pycache" HD_FAKE="$TMP/hd" BK_HANDOFF_DIR="$H" \
       BK_HERDR_WAIT=1 BK_HERDR_OPEN="touch $TMP/opened" BK_AGENT_STATE_DIR="$TMP/agents"
mkdir -p "$HOME" "$TMP/fake" "$HD_FAKE" "$BK_AGENT_STATE_DIR"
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
# codex falso: anota sus argumentos, uno por línea. Su --help ofrece --no-daemon y --add-dir, salvo que exista
# codex-sin-add-dir (un Codex que no la conoce: rechazaría el argumento y el chat no abriría)
cat >"$TMP/fake/codex" <<EOF
#!/bin/sh
if [ "\$1" = --help ]; then
  echo "      --no-daemon"
  [ -e "$TMP/codex-sin-add-dir" ] || echo "      --add-dir <DIR>"
  exit 0
fi
printf '%s\n' "\$@" >"$TMP/codex.args"
EOF
for b in claude gh open; do printf '#!/bin/sh\nexit 0\n' >"$TMP/fake/$b"; done
chmod +x "$TMP/fake"/*
export PATH="$TMP/fake:$PATH"
out=""; argv=""                         # los asigna tap_run

REPO="$TMP/proj"
tap_run out 0 git init -q -b main "$REPO"
tap_run out 0 git -C "$REPO" -c user.email=t@t -c user.name=t commit -q --allow-empty -m init
cd "$REPO" || exit 1

# --- Herdr: el chat y el chat nuevo de alt+h ---
export BK_BACKEND=herdr
# --dry-run no abre nada ni crea la carpeta
tap_run out 0 "$ROOT/bin/bk" --dry-run chat --proveedor codex
[ ! -e "$H" ]
tap_check $? "--dry-run no crea la carpeta de resúmenes" "$H"
tap_run out 0 "$ROOT/bin/bk" chat --proveedor codex
tap_run argv 0 jq -r '.terms | to_entries | last | .value.argv | join(" ")' "$HD_FAKE/state.json"
[[ "$argv" == *"bash -c codex --no-daemon --add-dir $H" ]]
tap_check $? "herdr: bk chat --proveedor codex abre con --add-dir" "$argv"
# bk la crea antes de abrir codex: es donde Codex va a escribir el resumen
[ -d "$H" ]
tap_check $? "la carpeta de resúmenes existe antes de abrir codex" "$H"
printf '# Seguir desde cx90: prueba\n' >"$H/cx90.md"
printf '{"provider": "codex", "cwd": "%s", "account": "default", "session": "proj"}' "$REPO" >"$H/cx90.json"
tap_run out 0 "$ROOT/bin/bk" --dry-run chat --desde cx90
[[ "$out" == *"exec codex --no-daemon --add-dir $H \"\$p\" || exec codex --no-daemon --add-dir $H"* ]]
tap_check $? "herdr: el chat nuevo de alt+h abre codex con --add-dir" "$out"

# --- tmux ---
export BK_BACKEND=tmux BK_CHAT_PROVIDER=codex
: >"$TMP/tmux.log"
tap_run out 0 "$ROOT/bin/bk" chat
tap_run argv 0 awk -F'\t' '$1 == "new-session" || $1 == "new-window" { print $(NF-1); exit }' "$TMP/tmux.log"
[ "$argv" = "codex --no-daemon --add-dir $H; exec \$SHELL" ]
tap_check $? "tmux: bk chat con codex abre con --add-dir" "$argv"

# --- los agentes y el ayudante no la reciben: el permiso es para que el chat guarde su resumen ---
tap_run out 0 "$ROOT/bin/bk" _agent_cmd "" codex gpt-x "hacé algo"
[[ "$out" == "codex --no-daemon -m gpt-x "* ]]
tap_check $? "bk run: un agente codex abre sin --add-dir" "$out"
tap_run out 0 "$ROOT/bin/bk" _ayuda
tap_run argv 0 head -2 "$TMP/codex.args"
[ "$argv" = "--no-daemon"$'\n'"-c" ]
tap_check $? "el ayudante abre codex sin --add-dir" "$argv"

# --- sin la opción en el --help, o con una carpeta que se partiría en palabras: como antes ---
: >"$TMP/codex-sin-add-dir"; : >"$TMP/tmux.log"
tap_run out 0 "$ROOT/bin/bk" chat
rm -f "$TMP/codex-sin-add-dir"
tap_run argv 0 awk -F'\t' '$1 == "new-session" || $1 == "new-window" { print $(NF-1); exit }' "$TMP/tmux.log"
[ "$argv" = "codex --no-daemon; exec \$SHELL" ]
tap_check $? "codex sin --add-dir en su --help: el chat abre sin la opción" "$argv"
: >"$TMP/tmux.log"
BK_HANDOFF_DIR="$TMP/con espacio" tap_run out 0 "$ROOT/bin/bk" chat
tap_run argv 0 awk -F'\t' '$1 == "new-session" || $1 == "new-window" { print $(NF-1); exit }' "$TMP/tmux.log"
[ "$argv" = "codex --no-daemon; exec \$SHELL" ]
tap_check $? "una carpeta de resúmenes con espacios no se pasa como --add-dir" "$argv"
[[ "$out" == *"pedir permiso"* ]]
tap_check $? "con una carpeta de resúmenes que no se puede pasar, bk avisa que Codex va a pedir permiso" "$out"
unset BK_CHAT_PROVIDER

tap_done
