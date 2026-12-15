#!/usr/bin/env bash
# Hablar con los agentes de otras máquinas en Herdr (#25):
# - bk ls lista los agentes y chats de todas las máquinas (incluso con el mismo nombre) con columna de máquina
# - bk say|peek|go aceptan <máquina>/<n> (número fijo o issue) y <máquina>/<nombre>, o buscan el nombre en todas
# - nombre repetido entre máquinas: sin tty sale con 3 y pide elegir; con tty pregunta en /dev/tty y usa el elegido
# - entrega con hc send <máquina>/<t>; si el agente remoto trabaja, hc exec --on <m> bk say encola allá
# - misma protección de menú abierto (texto bloqueado, número pasa con --force) y máquina caída sin frenar.
# shellcheck disable=SC2319  # tap_check recibe $? de la aserción inmediata ([ / [[)
set -u
HERE="$(cd "$(dirname "$0")" && pwd)"; ROOT="$(dirname "$HERE")"
# shellcheck disable=SC1091  # tap.sh se carga al correr
. "$ROOT/scripts/agents/tap.sh"
tap_begin "tests/test_herdr_remoto.sh"
TMP=$(mktemp -d); TMP=$(cd "$TMP" && pwd -P)
# shellcheck disable=SC2016  # se expande al salir, no ahora
tap_at_exit 'rm -rf "$TMP"'

unset TMUX TMUX_PANE HC_TERMINAL_ID ORCA_TERMINAL_HANDLE BK_BACKEND BK_ACCOUNT BK_ACCOUNT_CLAUDE BK_TASK_DIR BK_PROJECT BK_WS_NAME \
      WORKTREE_LOCK_AGENT WORKTREE_LOCK_PID BK_HC BK_HERDR_APP HERDR_APP_HOME BK_HD_IDS_LOCK BK_REMOTE
export HOME="$TMP/home" XDG_STATE_HOME="$TMP/state" BK_FORCE=1 BK_BOT=0 HD_FAKE="$TMP/hd" \
       BK_HANDOFF_DIR="$TMP/handoff" BK_HERDR_WAIT=1 BK_HERDR_OPEN="touch $TMP/opened" \
       BK_BACKEND=herdr BK_REMOTE_TTL=0 BK_REMOTE_TIMEOUT=2 PYTHONPYCACHEPREFIX="$TMP/pycache"
out=""

mkdir -p "$HOME" "$TMP/fake" "$HD_FAKE" "$HOME/.cache/sketchybar/agents"
for b in app hc; do
  n="hc"
  [ "$b" = app ] && n="herdr-app"
  printf '#!/bin/sh\nexec python3 "%s/herdr_fake.py" %s "$@"\n' "$HERE" "$b" >"$TMP/fake/$n"
done
for b in tmux gh open; do
  printf '#!/bin/sh\necho "%s $*" >> "%s/otros.log"\nexit 1\n' "$b" "$TMP" >"$TMP/fake/$b"
done
chmod +x "$TMP/fake"/*
: >"$TMP/otros.log"
export PATH="$TMP/fake:$PATH"

# Copia con human_cli de prueba para simular una terminal humana (como en tests/test_herdr.sh).
HWS="$TMP/human-ws"; mkdir -p "$HWS/bin" "$HWS/lib"
for f in "$ROOT"/* "$ROOT"/.[!.]*; do
  case "${f##*/}" in bin|lib) ;; *) ln -s "$f" "$HWS/${f##*/}" ;; esac
done
for f in "$ROOT"/lib/*; do
  case "${f##*/}" in human_cli.py|human_confirm.py) ;; *) ln -s "$f" "$HWS/lib/${f##*/}" ;; esac
done
cp "$ROOT/bin/bk" "$HWS/bin/bk"
printf 'import sys\nopen("%s/human_cli.log", "a").write(sys.argv[1] + "\\n")\n' "$TMP" >"$HWS/lib/human_cli.py"
# #69: el human_confirm real abre el diálogo de Touch ID; este anota <operación> <destino> y responde según HC_STUB
# (ok | cancel), como en tests/test_herdr.sh. Nunca abre UI.
printf 'import os, sys\nopen("%s/confirm.log", "a").write(" ".join(sys.argv[1:]) + "\\n")\nsys.exit(0 if os.environ.get("HC_STUB", "ok") == "ok" else 1)\n' "$TMP" >"$HWS/lib/human_confirm.py"
: >"$TMP/confirm.log"

# Runner de #182/#189 para pasos donde bk puede salir con 1 (en el rojo o al rechazar un menú / máquina caída).
cat >"$TMP/runner.sh" <<'SH'
#!/usr/bin/env bash
bash "$1"
echo $? >"$2"
exit 0
SH
chmod +x "$TMP/runner.sh"

# pty_run.py <respuesta> <cmd...>: corre el comando con una pty propia como /dev/tty para probar el selector interactivo.
cat >"$TMP/pty_run.py" <<'PY'
import fcntl, os, pty, select, subprocess, sys, termios, time

ans = sys.argv[1] + "\n"
cmd = sys.argv[2:]
master, slave = pty.openpty()

def child_setup():
    os.setsid()
    fcntl.ioctl(slave, termios.TIOCSCTTY, 0)

proc = subprocess.Popen(cmd, stdin=slave, stdout=slave, stderr=slave, preexec_fn=child_setup, close_fds=True)
os.close(slave)
buf, sent = b"", False
deadline = time.time() + 10
while time.time() < deadline:
    r, _, _ = select.select([master], [], [], 0.05)
    if r:
        try:
            chunk = os.read(master, 4096)
        except OSError:
            break
        if not chunk:
            break
        buf += chunk
        if not sent and b"\xe2\x80\xba" in buf:
            os.write(master, ans.encode("utf-8"))
            sent = True
    elif proc.poll() is not None:
        break
os.close(master)
rc = proc.wait(timeout=5)
sys.stdout.write(buf.decode("utf-8", "replace"))
sys.exit(rc)
PY

STATE="$HOME/.cache/sketchybar/agents"

# Mundo base:
# - local: chat proj (t1, bk.id=1) y agente i7 (t2, bk.id=2, libre)
# - pc (conectada): agente i7 (pc/t9, bk.id=2, libre — mismo nombre y bk.id que local),
#                   agente i50 (pc/t8, bk.id=3, ref=#50, preguntando),
#                   chat proj (pc/t10, bk.id=1, bk.name="Idea remota")
# - lenta (conectada pero su bk no responde a hc exec)
# - caida (desconectada, con terminal caida/t4 i9)
world() {
  rm -f "$HD_FAKE/log" "$HD_FAKE"/exec-* "$HD_FAKE"/screen-* "$STATE"/*.json "$HOME/.cache/bk/remote-states.json"
  cat >"$HD_FAKE/state.json" <<'JSON'
{
  "n": 2,
  "tabs": 2,
  "view": ["sp1", "tb1"],
  "spaces": [
    {"id": "sp1", "name": "proj", "folder": "/tmp/proj", "tabs": [
      {"id": "tb1", "name": "chat", "terminals": ["t1"]},
      {"id": "tb2", "name": "i7", "terminals": ["t2"]}
    ]}
  ],
  "terms": {
    "t1": {"labels": {"herdr.space": "sp1", "herdr.tab": "tb1", "bk.kind": "chat", "bk.win": "proj", "bk.project": "proj", "bk.id": "1"}, "cwd": "/tmp/proj", "argv": ["claude"]},
    "t2": {"labels": {"herdr.space": "sp1", "herdr.tab": "tb2", "bk.kind": "agent", "bk.win": "i7", "bk.project": "proj", "bk.role": "implementer", "bk.ref": "#7", "bk.id": "2"}, "cwd": "/tmp/proj-wt/7", "argv": ["claude"]},
    "pc/t9": {"labels": {"herdr.space": "spx", "herdr.tab": "tb9", "bk.kind": "agent", "bk.win": "i7", "bk.project": "otro", "bk.role": "implementer", "bk.ref": "#7", "bk.id": "2"}, "cwd": "/home/pc/otro-wt/7", "argv": ["claude"]},
    "pc/t8": {"labels": {"herdr.space": "spx", "herdr.tab": "tb8", "bk.kind": "agent", "bk.win": "i50", "bk.project": "otro", "bk.role": "implementer", "bk.ref": "#50", "bk.id": "3"}, "cwd": "/home/pc/otro-wt/50", "argv": ["claude"]},
    "pc/t10": {"labels": {"herdr.space": "spx", "herdr.tab": "tb10", "bk.kind": "chat", "bk.win": "proj", "bk.project": "proj", "bk.name": "Idea remota", "bk.id": "1"}, "cwd": "/home/pc/proj", "argv": ["claude"]},
    "caida/t4": {"labels": {"herdr.space": "spc", "herdr.tab": "tb4", "bk.kind": "agent", "bk.win": "i9", "bk.project": "caido", "bk.role": "implementer", "bk.ref": "#9", "bk.id": "4"}, "cwd": "/home/caida/repo-wt/9", "argv": ["claude"]}
  }
}
JSON
  printf 'pc connected\nlenta connected\ncaida disconnected\n' >"$HD_FAKE/machines"
  printf '{"pane": "t1", "state": "idle", "ts": 100}\n' >"$STATE/local-chat.json"
  printf '{"pane": "t2", "state": "idle", "ts": 100}\n' >"$STATE/local-i7.json"
  printf '[{"pane": "t9", "state": "idle", "ts": 100}, {"pane": "t8", "state": "waiting", "wait": "question", "ts": 100}, {"pane": "t10", "state": "idle", "ts": 100}]\n' >"$HD_FAKE/exec-pc-_states"
  printf 'pantalla local i7\n' >"$HD_FAKE/screen-t2"
  printf 'pantalla remota pc i7\n' >"$HD_FAKE/screen-pc-t9"
  printf '⏺ ¿Seguimos con el #50?\n' >"$HD_FAKE/screen-pc-t8"
  : >"$HD_FAKE/log"
}

step_script() {
  local path="$1"; shift
  {
    printf '#!/usr/bin/env bash\nset -euo pipefail\necho "STEP:ready"\nexec'
    local a
    for a in "$@"; do printf ' %q' "$a"; done
    printf '\n'
  } >"$path"
  chmod +x "$path"
}

# --- 1. bk ls: agentes y chats de todas las máquinas con columna de máquina, sin frenar por máquina caída ---
world
tap_run out 0 "$ROOT/bin/bk" ls
tap_no_traceback "$out"
n_i7=$(awk '/ i7 / {n++} END {print n+0}' <<<"$out")
[ "$n_i7" = "2" ]
tap_check $? "bk ls muestra los dos agentes aunque repitan ventana entre máquinas" "$out"
grep -qE 'i7 +local ' <<<"$out"
tap_check $? "bk ls muestra la columna local para el agente de esta máquina" "$out"
grep -qE 'i7 +pc ' <<<"$out"
tap_check $? "bk ls muestra la columna de la máquina remota en su agente" "$out"
grep -qE 'i50 +pc .*te pregunta' <<<"$out"
tap_check $? "bk ls muestra el estado remoto junto con su máquina" "$out"
grep -qE 'i9 +caida .*sin estado' <<<"$out"
tap_check $? "bk ls incluye la terminal de una máquina caída como sin estado sin fallar" "$out"
grep -qE 'proj +pc .*Idea remota' <<<"$out"
tap_check $? "bk ls incluye los chats remotos aunque compartan nombre de espacio con local" "$out"
log_txt=$(cat "$HD_FAKE/log" 2>/dev/null)
[[ "$log_txt" != *"hc exec --on caida"* ]]
tap_check $? "bk ls no ejecuta comandos en una máquina desconectada" "$log_txt"

# --- 2. bk say / peek / go por <máquina>/<n> (número fijo y número de issue) y <máquina>/<nombre> ---
world
: >"$TMP/confirm.log"
rm -f "$TMP/rc"; step_script "$TMP/s1.sh" "$HWS/bin/bk" say pc/3 "hola por numero fijo"
tap_run out 0 bash "$TMP/runner.sh" "$TMP/s1.sh" "$TMP/rc"
tap_no_traceback "$out"
grep -q '^STEP:ready$' <<<"$out"
tap_check $? "second marker: say pc/3 llegó al comando"
[ -f "$TMP/rc" ]
tap_check $? "say pc/3 guardó su código de salida"
rc=$(cat "$TMP/rc" 2>/dev/null)
[ "$rc" = "0" ]
tap_check $? "bk say <máquina>/<id> termina con 0" "rc=$rc out=$out"
[[ "$out" == *"→ pc/i50: hola por numero fijo"* ]]
tap_check $? "bk say <máquina>/<id> informa el envío al agente remoto" "$out"
grep -qx 'hc send pc/t8 hola por numero fijo' "$HD_FAKE/log"
tap_check $? "bk say <máquina>/<id> entrega con hc send <máquina>/<t>" "$out"
# #69: aceptado, una confirmación con el destino resuelto y un solo envío
[ "$(cat "$TMP/confirm.log")" = "bk say pc/i50" ] && [ "$(grep -c '^hc send' "$HD_FAKE/log")" = 1 ]
tap_check $? "bk say <máquina>/<id> confirma una vez el destino y envía una vez (#69)" "confirm=$(cat "$TMP/confirm.log") log=$(cat "$HD_FAKE/log")"
# #69: cancelado, cero envíos
world; : >"$TMP/confirm.log"
export HC_STUB=cancel
tap_run out 1 "$HWS/bin/bk" say pc/3 "no debe salir"
unset HC_STUB
log_txt=$(cat "$HD_FAKE/log" 2>/dev/null)
[[ "$log_txt" != *"hc send"* && "$log_txt" != *"no debe salir"* && "$out" == *"confirmación denegada"* ]]
tap_check $? "bk say <máquina>/<id> cancelado no envía nada y lo dice (#69)" "log=$log_txt out=$out"

world
rm -f "$TMP/rc"; step_script "$TMP/s2.sh" "$HWS/bin/bk" say pc/50 "hola por issue"
tap_run out 0 bash "$TMP/runner.sh" "$TMP/s2.sh" "$TMP/rc"
tap_no_traceback "$out"
grep -q '^STEP:ready$' <<<"$out"
tap_check $? "second marker: say pc/50 llegó al comando"
[ -f "$TMP/rc" ]
tap_check $? "say pc/50 guardó su código de salida"
rc=$(cat "$TMP/rc" 2>/dev/null)
[ "$rc" = "0" ]
tap_check $? "bk say <máquina>/<issue> termina con 0" "rc=$rc out=$out"
grep -qx 'hc send pc/t8 hola por issue' "$HD_FAKE/log"
tap_check $? "bk say <máquina>/<issue> entrega con hc send <máquina>/<t>" "$out"

world
rm -f "$TMP/rc"; step_script "$TMP/s3.sh" "$HWS/bin/bk" say pc/i7 "hola al i7 de pc"
tap_run out 0 bash "$TMP/runner.sh" "$TMP/s3.sh" "$TMP/rc"
tap_no_traceback "$out"
grep -q '^STEP:ready$' <<<"$out"
tap_check $? "second marker: say pc/i7 llegó al comando"
[ -f "$TMP/rc" ]
tap_check $? "say pc/i7 guardó su código de salida"
rc=$(cat "$TMP/rc" 2>/dev/null)
[ "$rc" = "0" ]
tap_check $? "bk say <máquina>/<ventana> desambigua un nombre repetido" "rc=$rc out=$out"
log_txt=$(cat "$HD_FAKE/log" 2>/dev/null)
[[ "$log_txt" == *"hc send pc/t9 hola al i7 de pc"* && "$log_txt" != *"hc send t2"* ]]
tap_check $? "bk say <máquina>/<ventana> escribe en la otra máquina y no en la local" "$log_txt"

world
rm -f "$TMP/rc"; step_script "$TMP/s4.sh" "$ROOT/bin/bk" peek pc/i7
tap_run out 0 bash "$TMP/runner.sh" "$TMP/s4.sh" "$TMP/rc"
tap_no_traceback "$out"
grep -q '^STEP:ready$' <<<"$out"
tap_check $? "second marker: peek pc/i7 llegó al comando"
[ -f "$TMP/rc" ]
tap_check $? "peek pc/i7 guardó su código de salida"
rc=$(cat "$TMP/rc" 2>/dev/null)
[ "$rc" = "0" ]
tap_check $? "bk peek <máquina>/<ventana> termina con 0" "rc=$rc out=$out"
[[ "$out" == *"pantalla remota pc i7"* && "$out" != *"pantalla local i7"* ]]
tap_check $? "bk peek <máquina>/<ventana> lee la pantalla de esa máquina" "$out"

world
rm -f "$TMP/rc"; step_script "$TMP/s5.sh" "$ROOT/bin/bk" go pc/3
tap_run out 0 bash "$TMP/runner.sh" "$TMP/s5.sh" "$TMP/rc"
tap_no_traceback "$out"
grep -q '^STEP:ready$' <<<"$out"
tap_check $? "second marker: go pc/3 llegó al comando"
[ -f "$TMP/rc" ]
tap_check $? "go pc/3 guardó su código de salida"
rc=$(cat "$TMP/rc" 2>/dev/null)
[ "$rc" = "0" ]
tap_check $? "bk go <máquina>/<id> termina con 0" "rc=$rc out=$out"
log_txt=$(cat "$HD_FAKE/log" 2>/dev/null)
[[ "$log_txt" == *'space.select {"id": "spx"}'* && "$log_txt" == *'tab.select {"id": "tb8"}'* && "$log_txt" == *'pane.focus {"terminal": "pc/t8"}'* ]]
tap_check $? "bk go <máquina>/<id> enfoca el espacio, la pestaña y la terminal remota" "$log_txt"

# --- 3. Buscar por nombre en todas las máquinas (con otra máquina colgada/caída) ---
world
rm -f "$TMP/rc"; step_script "$TMP/s6.sh" "$HWS/bin/bk" say "Idea remota" "hola chat remoto"
tap_run out 0 bash "$TMP/runner.sh" "$TMP/s6.sh" "$TMP/rc"
tap_no_traceback "$out"
grep -q '^STEP:ready$' <<<"$out"
tap_check $? "second marker: say por nombre en todas llegó al comando"
[ -f "$TMP/rc" ]
tap_check $? "say por nombre en todas guardó su código de salida"
rc=$(cat "$TMP/rc" 2>/dev/null)
[ "$rc" = "0" ]
tap_check $? "bk say <nombre> encuentra una sesión remota buscando en todas las máquinas" "rc=$rc out=$out"
log_txt=$(cat "$HD_FAKE/log" 2>/dev/null)
[[ "$log_txt" == *"hc send pc/t10 hola chat remoto"* ]]
tap_check $? "bk say <nombre> entrega a la terminal remota aunque otra máquina no responda" "$log_txt"

# --- 4. Nombre repetido en dos máquinas: sin tty sale con 3; con tty pregunta cuál y entrega al elegido ---
world
tap_run out 3 "$HWS/bin/bk" say i7 "mensaje ambiguo"
tap_no_traceback "$out"
[ "$TAP_RC" -eq 3 ]
tap_check $? "bk say con nombre repetido entre máquinas sin tty sale con 3" "rc=$TAP_RC out=$out"
[[ "$out" == *"local"* && "$out" == *"pc"* && "$out" == *"pc/i7"* ]]
tap_check $? "bk say con nombre repetido lista ambas máquinas y explica cómo elegir" "$out"
log_txt=$(cat "$HD_FAKE/log" 2>/dev/null)
[[ "$log_txt" != *"hc send"* ]]
tap_check $? "bk say con nombre repetido sin tty no escribe en ninguna máquina" "$log_txt"

world
tap_run out 3 "$ROOT/bin/bk" peek i7
tap_no_traceback "$out"
[ "$TAP_RC" -eq 3 ]
tap_check $? "bk peek con nombre repetido entre máquinas sin tty sale con 3" "rc=$TAP_RC"

world
tap_run out 3 "$ROOT/bin/bk" go i7
tap_no_traceback "$out"
[ "$TAP_RC" -eq 3 ]
tap_check $? "bk go con nombre repetido entre máquinas sin tty sale con 3" "rc=$TAP_RC"

world
printf '[{"pane": "t9", "state": "waiting", "wait": "question", "ts": 100}, {"pane": "t8", "state": "idle", "ts": 100}]\n' >"$HD_FAKE/exec-pc-_states"
tap_run out 3 "$HWS/bin/bk" say i7 "sigue ambiguo"
tap_no_traceback "$out"
[ "$TAP_RC" -eq 3 ]
tap_check $? "bk say con nombre repetido entre máquinas sigue pidiendo elegir aunque solo una espere" "rc=$TAP_RC out=$out"

world
tap_run out 0 python3 "$TMP/pty_run.py" "pc/i7" "$HWS/bin/bk" say i7 "elegido interactivo"
tap_no_traceback "$out"
log_txt=$(cat "$HD_FAKE/log" 2>/dev/null)
[[ "$log_txt" == *"hc send pc/t9 elegido interactivo"* && "$log_txt" != *"hc send t2"* ]]
tap_check $? "bk say con nombre repetido en una terminal pregunta cuál y escribe en la elegida" "log=$log_txt out=$out"

# --- 5. Agente remoto trabajando: hc exec --on <m> bk say encola allá (salvo --now) ---
world
printf '[{"pane": "t9", "state": "idle", "ts": 100}, {"pane": "t8", "state": "working", "ts": 100}]\n' >"$HD_FAKE/exec-pc-_states"
printf '→ i50 está trabajando: encolado\n' >"$HD_FAKE/exec-pc-say"
# #69: cancelado, no encola en la otra máquina ni le escribe
: >"$HD_FAKE/log"; : >"$TMP/confirm.log"
export HC_STUB=cancel
tap_run out 1 "$HWS/bin/bk" say i50 "no debe encolarse"
unset HC_STUB
log_txt=$(cat "$HD_FAKE/log" 2>/dev/null)
[[ "$log_txt" != *"hc exec --on pc bk say"* && "$log_txt" != *"hc send"* && "$out" == *"confirmación denegada"* ]]
tap_check $? "bk say a un agente remoto que trabaja, cancelado, no encola allá (#69)" "log=$log_txt out=$out"
: >"$HD_FAKE/log"; : >"$TMP/confirm.log"
tap_run out 0 "$HWS/bin/bk" say i50 "para cuando termines"
[ "$(cat "$TMP/confirm.log")" = "bk say pc/i50" ] && [ "$(grep -c '^hc exec --on pc bk say' "$HD_FAKE/log")" = 1 ]
tap_check $? "bk say a un agente remoto que trabaja confirma una vez y encola una vez (#69)" "confirm=$(cat "$TMP/confirm.log") log=$(cat "$HD_FAKE/log")"
tap_no_traceback "$out"
log_txt=$(cat "$HD_FAKE/log" 2>/dev/null)
[[ "$log_txt" == *"hc exec --on pc bk say "*"i50 para cuando termines"* && "$log_txt" != *"hc send"* ]]
tap_check $? "bk say a un agente remoto que trabaja encola allá con hc exec --on <m> bk say" "$log_txt"
[[ "$out" == *"encolado"* ]]
tap_check $? "bk say a un agente remoto que trabaja avisa que quedó encolado" "$out"

: >"$HD_FAKE/log"
tap_run out 0 "$HWS/bin/bk" say --now i50 "ahora mismo"
tap_no_traceback "$out"
log_txt=$(cat "$HD_FAKE/log" 2>/dev/null)
[[ "$log_txt" == *"hc send pc/t8 ahora mismo"* && "$log_txt" != *"hc exec --on pc bk say"* ]]
tap_check $? "bk say --now a un agente remoto que trabaja entrega directo con hc send" "$log_txt"

# --- 6. Protección de menú abierto en el agente remoto ---
world
printf '¿Aprobar cambio?\n❯ 1. Sí\n  2. No\nEnter to select · Esc to cancel\n' >"$HD_FAKE/screen-pc-t8"
rm -f "$TMP/rc"; step_script "$TMP/s7.sh" "$HWS/bin/bk" say pc/i50 "mejor explicame"
tap_run out 0 bash "$TMP/runner.sh" "$TMP/s7.sh" "$TMP/rc"
tap_no_traceback "$out"
grep -q '^STEP:ready$' <<<"$out"
tap_check $? "second marker: say con menú abierto en remoto llegó al comando"
[ -f "$TMP/rc" ]
tap_check $? "say con menú abierto en remoto guardó su código de salida"
rc=$(cat "$TMP/rc" 2>/dev/null)
[ "$rc" = "1" ]
tap_check $? "bk say con menú abierto en remoto rechaza texto con código 1" "rc=$rc out=$out"
[[ "$out" == *"tiene un menú abierto"* ]]
tap_check $? "bk say con menú abierto en remoto avisa del menú" "$out"
log_txt=$(cat "$HD_FAKE/log" 2>/dev/null)
[[ "$log_txt" != *"hc send"* && "$log_txt" != *"hc exec --on pc bk say"* ]]
tap_check $? "bk say con menú abierto en remoto no manda ni encola texto" "$log_txt"

rm -f "$TMP/rc"; : >"$HD_FAKE/log"
step_script "$TMP/s8.sh" "$HWS/bin/bk" say pc/i50 2
tap_run out 0 bash "$TMP/runner.sh" "$TMP/s8.sh" "$TMP/rc"
tap_no_traceback "$out"
grep -q '^STEP:ready$' <<<"$out"
tap_check $? "second marker: say número con menú abierto en remoto llegó al comando"
[ -f "$TMP/rc" ]
tap_check $? "say número con menú abierto en remoto guardó su código de salida"
rc=$(cat "$TMP/rc" 2>/dev/null)
[ "$rc" = "0" ]
tap_check $? "bk say con menú abierto en remoto deja pasar un número" "rc=$rc out=$out"
log_txt=$(cat "$HD_FAKE/log" 2>/dev/null)
[[ "$log_txt" == *"hc send --force pc/t8 2"* ]]
tap_check $? "bk say con menú abierto en remoto manda el número con --force" "$log_txt"

# --- 7. Máquina caída al escribir directo ---
world
rm -f "$TMP/rc"; step_script "$TMP/s9.sh" "$HWS/bin/bk" say caida/i9 "hola"
tap_run out 0 bash "$TMP/runner.sh" "$TMP/s9.sh" "$TMP/rc"
tap_no_traceback "$out"
grep -q '^STEP:ready$' <<<"$out"
tap_check $? "second marker: say a máquina caída llegó al comando"
[ -f "$TMP/rc" ]
tap_check $? "say a máquina caída guardó su código de salida"
rc=$(cat "$TMP/rc" 2>/dev/null)
[ "$rc" = "1" ]
tap_check $? "bk say a un agente de una máquina caída falla con 1 sin colgarse" "rc=$rc out=$out"
[[ "$out" == *"no pude escribirle a caida/i9"* ]]
tap_check $? "bk say a una máquina caída explica a qué agente no pudo escribirle" "$out"

tap_done
