#!/usr/bin/env bash
# #147: los mensajes de bk say entre agentes (#145) quedan anotados y se ven en bk mensajes y en la barra de Herdr.
# Herdr falso (tests/herdr_fake.py), XDG_STATE_HOME en un tmp y human_cli.py falso: nunca toca nada real.
# shellcheck disable=SC2319  # tap_check recibe $? de la aserción inmediata ([ / [[)
set -u
HERE="$(cd "$(dirname "$0")" && pwd)"; ROOT="$(dirname "$HERE")"
# shellcheck source=/dev/null
. "$ROOT/scripts/agents/tap.sh"
tap_begin "tests/test_mensajes.sh"
TMP=$(cd "$(mktemp -d)" && pwd -P)
# shellcheck disable=SC2016  # se expande al salir
tap_at_exit 'rm -rf "$TMP"'
unset TMUX TMUX_PANE HC_TERMINAL_ID BK_BACKEND BK_TASK_DIR BK_PROJECT BK_WS_NAME BK_REMOTE
export HOME="$TMP/home" XDG_STATE_HOME="$TMP/state" HD_FAKE="$TMP/herdr" BK_FORCE=1 BK_BOT=0 BK_REMOTE_TTL=0 \
       BK_HC="$TMP/hc" BK_HERDR_APP="$TMP/herdr-app" BK_CONFIRM_LOG="$TMP/confirm.log" \
       PYTHONPYCACHEPREFIX="$TMP/pycache" BK_BACKEND=herdr HC_TERMINAL_ID=t2
LOG="$XDG_STATE_HOME/bk/mensajes.jsonl"; STATE="$HOME/.cache/sketchybar/agents"
mkdir -p "$HOME" "$HD_FAKE" "$STATE"
printf '#!/bin/sh\nexec python3 "%s/herdr_fake.py" hc "$@"\n' "$HERE" >"$BK_HC"
printf '#!/bin/sh\nexec python3 "%s/herdr_fake.py" app "$@"\n' "$HERE" >"$BK_HERDR_APP"
chmod +x "$BK_HC" "$BK_HERDR_APP"
# ws <carpeta> <código de human_cli>: una copia de bk con un human_cli que dice agente (1) o persona (0)
ws() {
  mkdir -p "$1/bin" "$1/lib"
  for f in "$ROOT"/lib/*; do
    case "${f##*/}" in human_cli.py|human_confirm.py) ;; *) ln -s "$f" "$1/lib/${f##*/}" ;; esac
  done
  cp "$ROOT/bin/bk" "$1/bin/bk"
  printf 'raise SystemExit(%s)\n' "$2" >"$1/lib/human_cli.py"
  printf 'import os, sys\nopen(os.environ["BK_CONFIRM_LOG"], "a").write(" ".join(sys.argv[1:]) + "\\n")\n' >"$1/lib/human_confirm.py"
}
ws "$TMP/agente" 1; ws "$TMP/persona" 0
world() {
  rm -f "$HD_FAKE/log" "$HD_FAKE"/screen-* "$STATE"/*.json "$LOG"
  cat >"$HD_FAKE/state.json" <<JSON
{"n":3,"tabs":3,"spaces":[],"view":[null,null],"terms":{
 "t1":{"labels":{"bk.kind":"chat","bk.win":"chat-proj","bk.id":"1"},"cwd":"$TMP","argv":["claude"]},
 "t2":{"labels":{"bk.kind":"agent","bk.win":"i42","bk.id":"2"},"cwd":"$TMP","argv":["claude"]},
 "t3":{"labels":{"bk.kind":"agent","bk.win":"i7","bk.id":"3"},"cwd":"$TMP","argv":["claude"]}}}
JSON
}
rc=0; out=""
say_() { rc=0; out=$(trap - ERR; "$1/bin/bk" say "${@:2}" 2>&1) || rc=$?; }
nlog() { if [ -f "$LOG" ]; then grep -c . "$LOG" || true; else echo 0; fi; }
# field <clave>: esa clave del último mensaje anotado; vacío si no hay ninguno (no corta el caso)
field() { python3 -c 'import json,sys
try: print(json.loads(open(sys.argv[1]).read().splitlines()[-1])[sys.argv[2]])
except (OSError, IndexError, KeyError, ValueError): print("")' "$LOG" "$1"; }

# 1. Un bk say de un agente que llega queda anotado: de, a, terminal, cómo y el texto (sin la marca)
world
say_ "$TMP/agente" i7 "ya está el PR 12"
[ "$rc" = 0 ] && [ "$(nlog)" = 1 ] && [ "$(field from)" = i42 ] && [ "$(field to)" = i7 ] && [ "$(field terminal)" = t3 ] \
  && [ "$(field how)" = sent ] && [ "$(field text)" = "ya está el PR 12" ]
tap_check $? "mensajes-agente-llega-se-anota" "rc=$rc out=$out log=$(cat "$LOG" 2>/dev/null || true)"

# 1b. Si el destino trabaja y tiene tarea, se encola (ADR-005 D8) y queda anotado como encolado
world
tap_run out 0 python3 "$ROOT/lib/tasks.py" create proj 7-implementer --role implementer --window i7
td=$(sed -n 1p <<<"$out")
tap_run out 0 python3 "$ROOT/lib/tasks.py" start "$td" --window i7
printf '{"pane":"t3","state":"working","ts":%s}\n' "$(date +%s)" >"$STATE/s-t3.json"
say_ "$TMP/agente" i7 "para después"
[ "$rc" = 0 ] && [[ "$out" == *encolado* ]] && [ "$(field how)" = queued ] && [ "$(field text)" = "para después" ]
tap_check $? "mensajes-encolado-se-anota-como-encolado" "rc=$rc out=$out td=$td log=$(cat "$LOG" 2>/dev/null || true)"
rm -f "$STATE/s-t3.json"

# 2. Rechazado (menú abierto) no se anota; el de una persona tampoco
world
printf 'Do you want to proceed?\n❯ 1. Yes\n  2. No\nEnter to select · Esc to cancel\n' >"$HD_FAKE/screen-t3"
say_ "$TMP/agente" i7 "sí"
[ "$rc" = 1 ] && [ "$(nlog)" = 0 ]
tap_check $? "mensajes-rechazado-no-se-anota" "rc=$rc log=$(nlog)"
world
say_ "$TMP/persona" i7 "hola, soy yo"
[ "$rc" = 0 ] && [ "$(nlog)" = 0 ]
tap_check $? "mensajes-de-una-persona-no-se-anota" "rc=$rc out=$out log=$(nlog)"

# 3. bk mensajes: el más nuevo primero, con de → a
world
say_ "$TMP/agente" i7 "primero"; say_ "$TMP/agente" 1 "segundo"
rc=0; out=$(trap - ERR; "$TMP/agente/bin/bk" mensajes 2>&1) || rc=$?
first=$(sed -n 1p <<<"$out"); second=$(sed -n 2p <<<"$out")
[ "$rc" = 0 ] && [[ "$first" == *"i42 → chat-proj"*"segundo"* ]] && [[ "$second" == *"i42 → i7"*"primero"* ]]
tap_check $? "mensajes-bk-mensajes-mas-nuevo-primero" "rc=$rc out=$out"

# 4. El módulo: recorta, limpia escapes, guarda los últimos KEEP y recent() trae el último por terminal y por tiempo
tap_run out 0 python3 -I -c '
import os, sys, time
sys.path.insert(0, sys.argv[1])
import mensajes as M
M.KEEP = 3
for i in range(5):
    M.add("i42", "i7", "t3", "sent", f"m{i}", now=1000 + i)
M.add("i9", "i7", "t3", "queued", "x\x1b[31m" + "y" * 300, now=1010)
M.add("i9", "chat", "t1", "sent", "viejo", now=1)
it = M.items()
r = M.recent(10, now=1100)
print(len(it), it[0]["text"], len(it[-2]["text"]), "\x1b" in it[-2]["text"], sorted(r), r["t3"]["from"], r["t3"]["how"])
' "$ROOT/lib"
[ "$out" = "3 m4 200 False ['t3'] i9 queued" ]
tap_check $? "mensajes-modulo-recorta-limpia-y-recent" "got '$out'"

# 5. bk _subagents (lo que lee la barra de Herdr) trae el último mensaje reciente por terminal
world
say_ "$TMP/agente" i7 "para la barra"
tap_run out 0 python3 -c 'import json, sys; sys.path.insert(0, sys.argv[1]); import herdr_subagents as H
m = H.snapshot().get("messages", {}); print(m.get("t3", {}).get("from"), m.get("t3", {}).get("text"))' "$ROOT/lib"
[ "$out" = "i42 para la barra" ]
tap_check $? "mensajes-subagents-trae-el-reciente" "got '$out'"

# 6. La barra de agentes: msgText arma «← i42» y withMessages lo pone en la segunda línea de su destino
if command -v node >/dev/null; then
  tap_run out 0 node --input-type=module - "$ROOT" <<'JS'
import fs from 'node:fs';
const source=fs.readFileSync(`${process.argv[2]}/herdr/mods/agentes/main.js`,'utf8').replace(/^import .*;$/gm,'').replace('export default class Agents','class Agents');
const el=()=>new Proxy(()=>{},{get:()=>el(),apply:()=>el()});
const {msgText}=new Function('View','div','svg','h_flex','v_flex','agents','run','home',source+';return {msgText};')(class{},el,el,el,el,()=>[],()=>{},()=>'/h');
console.log(JSON.stringify([msgText({t3:{from:'i42',ago_min:2}},'t3'),msgText({t3:{from:'i42',ago_min:0}},'t3'),msgText({},'t3'),msgText(undefined,'t3')]));
JS
  [ "$out" = '["← i42 · hace 2m","← i42","",""]' ]
  tap_check $? "mensajes-barra-msgText" "got '$out'"
  # Cableado: lee "messages" de bk _subagents y la marca va primero en las dos formas de la segunda línea
  src="$ROOT/herdr/mods/agentes/main.js"
  grep -q 'this.messages = data.messages ?? {};' "$src" && grep -q 'const msg = msgText(this.messages, a.address)' "$src" \
    && [ "$(grep -c 'return \[msg, bgText(a)' "$src")" = 2 ]
  tap_check $? "mensajes-barra-cableado" "src=$src"
else
  tap_skip "mensajes-barra-msgText" "node no está instalado"
  tap_skip "mensajes-barra-cableado" "node no está instalado"
fi

tap_done
