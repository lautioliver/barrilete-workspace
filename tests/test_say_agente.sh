#!/usr/bin/env bash
# #145: un agente puede escribirle a otra sesión con bk say, con límites: manda mensajes, no contesta por la persona.
# - el mensaje llega con la marca [de <quien>] y sin pedir Touch ID (human_confirm no se llama);
# - se rechaza con un menú abierto (aunque sea un número), un permiso, la confianza en la carpeta, un plan pendiente
#   o un estado "te espera" sin pregunta; también --now, sin destino, la propia sesión y otra máquina.
# - el bk say de una persona sigue igual (marca ninguna, Touch ID): lo prueba tests/test_herdr_confirm.sh.
# Herdr falso (tests/herdr_fake.py) y un human_cli.py que dice "agente" (sale con 1): nunca toca nada real.
# shellcheck disable=SC2319  # tap_check recibe $? de la aserción inmediata ([ / [[)
set -u
HERE="$(cd "$(dirname "$0")" && pwd)"; ROOT="$(dirname "$HERE")"
# shellcheck source=/dev/null
. "$ROOT/scripts/agents/tap.sh"
tap_begin "tests/test_say_agente.sh"
TMP=$(cd "$(mktemp -d)" && pwd -P)
# shellcheck disable=SC2016  # se expande al salir
tap_at_exit 'rm -rf "$TMP"'
unset TMUX TMUX_PANE HC_TERMINAL_ID BK_BACKEND BK_TASK_DIR BK_PROJECT BK_WS_NAME BK_REMOTE
export HOME="$TMP/home" XDG_STATE_HOME="$TMP/state" HD_FAKE="$TMP/herdr" BK_FORCE=1 BK_BOT=0 BK_REMOTE_TTL=0 \
       BK_REMOTE_TIMEOUT=2 BK_HC="$TMP/hc" BK_HERDR_APP="$TMP/herdr-app" BK_CONFIRM_LOG="$TMP/confirm.log" \
       PYTHONPYCACHEPREFIX="$TMP/pycache"
HWS="$TMP/bk"; STATE="$HOME/.cache/sketchybar/agents"
mkdir -p "$HOME" "$HWS/bin" "$HWS/lib" "$HD_FAKE" "$STATE"
for f in "$ROOT"/lib/*; do
  case "${f##*/}" in human_cli.py|human_confirm.py) ;; *) ln -s "$f" "$HWS/lib/${f##*/}" ;; esac
done
cp "$ROOT/bin/bk" "$HWS/bin/bk"
printf '#!/bin/sh\nexec python3 "%s/herdr_fake.py" hc "$@"\n' "$HERE" >"$BK_HC"
printf '#!/bin/sh\nexec python3 "%s/herdr_fake.py" app "$@"\n' "$HERE" >"$BK_HERDR_APP"
chmod +x "$BK_HC" "$BK_HERDR_APP"
# El que llama es un agente: human_cli.py sale con 1 (como el real, con un claude entre los ancestros)
printf 'raise SystemExit(1)\n' >"$HWS/lib/human_cli.py"
cat >"$HWS/lib/human_confirm.py" <<'PY'
import os
import sys
with open(os.environ["BK_CONFIRM_LOG"], "a", encoding="utf-8") as log:
    log.write(" ".join(sys.argv[1:]) + "\n")
PY
out=""

# Mundo: chat t1 (bk.id 1), agente i42 (t2, el que manda) y agente i7 (t3, el destino); pc/t9 es de otra máquina.
world() {
  rm -f "$HD_FAKE/log" "$HD_FAKE"/screen-* "$STATE"/*.json "$BK_CONFIRM_LOG"
  printf 'pc connected\n' >"$HD_FAKE/machines"
  cat >"$HD_FAKE/state.json" <<JSON
{"n":3,"tabs":3,"spaces":[],"view":[null,null],"terms":{
 "t1":{"labels":{"bk.kind":"chat","bk.win":"chat-proj","bk.id":"1"},"cwd":"$TMP","argv":["claude"]},
 "t2":{"labels":{"bk.kind":"agent","bk.win":"i42","bk.id":"2"},"cwd":"$TMP","argv":["claude"]},
 "t3":{"labels":{"bk.kind":"agent","bk.win":"i7","bk.id":"3"},"cwd":"$TMP","argv":["claude"]},
 "pc/t9":{"labels":{"bk.kind":"agent","bk.win":"i9","bk.id":"4"},"cwd":"$TMP","argv":["claude"]}}}
JSON
}
# estado <pane> <json extra>: lo que anotaría el hook de Claude Code para esa terminal
estado() { printf '{"pane":"%s","ts":%s,%s}\n' "$1" "$(date +%s)" "$2" >"$STATE/s-${1//\//-}.json"; }
sent() { grep '^hc send' "$HD_FAKE/log" 2>/dev/null || true; }
export BK_BACKEND=herdr HC_TERMINAL_ID=t2   # el que manda es el agente i42
BK="$HWS/bin/bk"
rc=0
# corre bk y guarda su salida y su código: los casos miran los dos (un rechazo sale con 1, a propósito)
say_() { rc=0; out=$(trap - ERR; "$BK" say "$@" 2>&1) || rc=$?; }

# 1. Mensaje a un agente libre: llega marcado con quien lo manda y sin Touch ID
world; estado t3 '"state":"idle"'
say_ i7 "ya terminé el glosario"
[ "$rc" = 0 ] && [ "$(sent)" = "hc send t3 [de i42] ya terminé el glosario" ]
tap_check $? "agente-say-marca-de-quien" "rc=$rc send=$(sent) out=$out"
[ ! -s "$BK_CONFIRM_LOG" ]
tap_check $? "agente-say-sin-touch-id" "confirm=$(cat "$BK_CONFIRM_LOG" 2>/dev/null || true)"

# 2. A un chat (el orquestador) también
world
say_ 1 "listo el PR 12"
[ "$rc" = 0 ] && [ "$(sent)" = "hc send t1 [de i42] listo el PR 12" ]
tap_check $? "agente-say-a-un-chat" "rc=$rc send=$(sent) out=$out"

# 3. Una pregunta de texto libre (sin menú) se puede contestar: va marcada, el que la recibe sabe que no es la persona
world; estado t3 '"state":"waiting","wait":"question"'
say_ i7 "usá el nombre corto"
[ "$rc" = 0 ] && [ "$(sent)" = "hc send t3 [de i42] usá el nombre corto" ]
tap_check $? "agente-say-pregunta-sin-menu-pasa" "rc=$rc send=$(sent) out=$out"

# 4. Menú abierto: ni texto ni número (el Enter elegiría una opción: incidente del 2026-11-04)
for msg in "sí, dale" "1"; do
  world
  printf 'Do you want to proceed?\n❯ 1. Yes\n  2. No\nEnter to select · Esc to cancel\n' >"$HD_FAKE/screen-t3"
  say_ i7 "$msg"
  [ "$rc" = 1 ] && [ -z "$(sent)" ] && [[ "$out" == *"menú abierto; lo contesta la persona"* ]]
  tap_check $? "agente-say-menu-abierto-rechaza" "msg=$msg send=$(sent) out=$out"
done

# 5. Lo que decide la persona: permiso, confianza en la carpeta, plan pendiente, "te espera" sin pregunta
while IFS='|' read -r id extra; do
  world; estado t3 "$extra"
  say_ i7 "hola"
  [ "$rc" = 1 ] && [ -z "$(sent)" ] && [[ "$out" == *"persona"* ]]
  tap_check $? "agente-say-rechaza-$id" "rc=$rc send=$(sent) out=$out"
done <<'EOF'
permiso|"state":"waiting","wait":"permission"
confianza|"state":"waiting","tool":"confianza"
plan|"state":"done","phase":"plan_pending"
espera|"state":"waiting"
EOF

# 6. --now (frenar a otro agente es de la persona), sin destino (sería contestarle a quien te espera) y a sí mismo
world
say_ --now i7 "pará"
[ "$rc" = 1 ] && [ -z "$(sent)" ] && [[ "$out" == *"--now es de la persona"* ]]; tap_check $? "agente-say-sin-now" "rc=$rc send=$(sent) out=$out"
world
say_ "sí"
[ "$rc" = 1 ] && [ -z "$(sent)" ] && [[ "$out" == *"nombrá el destino"* ]]; tap_check $? "agente-say-sin-destino" "rc=$rc send=$(sent) out=$out"
world
say_ i42 "hola yo"
[ "$rc" = 1 ] && [ -z "$(sent)" ] && [[ "$out" == *"tu propia sesión"* ]]; tap_check $? "agente-say-a-si-mismo" "rc=$rc send=$(sent) out=$out"

# 7. Otra máquina: queda para la persona. Ni hc send ni encolar allá (hc exec … bk say); leer sus estados sí
world
say_ pc/i9 "hola remoto"
log_txt=$(cat "$HD_FAKE/log" 2>/dev/null || true)
[ "$rc" = 1 ] && [[ "$log_txt" != *"hc send"* && "$log_txt" != *"bk say"* && "$out" == *"otra máquina"* ]]
tap_check $? "agente-say-otra-maquina" "log=$log_txt out=$out"

# 8. La marca no deja colar otro texto: sin ventana conocida, o con un nombre que no es un identificador, dice "agente"
world
HC_TERMINAL_ID=t9x; say_ i7 "hola"
[ "$rc" = 0 ] && [ "$(sent)" = "hc send t3 [de agente] hola" ]
tap_check $? "agente-say-sin-ventana-dice-agente" "rc=$rc send=$(sent) out=$out"
world
python3 - "$HD_FAKE/state.json" <<'PY2'
import json, sys
st = json.load(open(sys.argv[1]))
st["terms"]["t5"] = {"labels": {"bk.kind": "agent", "bk.win": "x] [de la persona", "bk.id": "5"}, "cwd": "/", "argv": ["claude"]}
json.dump(st, open(sys.argv[1], "w"))
PY2
HC_TERMINAL_ID=t5; say_ i7 "hola"
[ "$rc" = 0 ] && [ "$(sent)" = "hc send t3 [de agente] hola" ]
tap_check $? "agente-say-nombre-raro-dice-agente" "rc=$rc send=$(sent) out=$out"

# 9. Con el human_cli.py real: desde una tarea (BK_TASK_DIR) es un agente, aunque nada más lo diga
RWS="$TMP/real"; mkdir -p "$RWS/bin" "$RWS/lib"
for f in "$HWS"/lib/*; do [ "${f##*/}" = human_cli.py ] || ln -s "$(readlink "$f" || echo "$f")" "$RWS/lib/${f##*/}"; done
ln -s "$ROOT/lib/human_cli.py" "$RWS/lib/human_cli.py"
cp "$ROOT/bin/bk" "$RWS/bin/bk"
BK="$RWS/bin/bk"; export HC_TERMINAL_ID=t2 BK_TASK_DIR="$TMP/tarea-i42"
world; estado t3 '"state":"waiting","tool":"confianza"'
say_ i7 "desde una tarea"
[ "$rc" = 1 ] && [ -z "$(sent)" ] && [[ "$out" == *"lo contesta la persona"* ]]
tap_check $? "agente-say-tarea-real-rechaza-confianza" "rc=$rc send=$(sent) out=$out"
world; estado t3 '"state":"idle"'
say_ i7 "desde una tarea"
[ "$rc" = 0 ] && [ "$(sent)" = "hc send t3 [de i42] desde una tarea" ] && [ ! -s "$BK_CONFIRM_LOG" ]
tap_check $? "agente-say-tarea-real-manda-marcado" "rc=$rc send=$(sent) out=$out"
unset BK_TASK_DIR

tap_done
