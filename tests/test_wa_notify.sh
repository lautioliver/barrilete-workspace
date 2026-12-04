#!/usr/bin/env bash
# bk wa / lib/wa_notify.py: avisos por WhatsApp. Todo en una carpeta temporal y en dry-run (no manda nada a Kapso),
# con `security` y `launchctl` falsos en el PATH (no tocan el llavero ni el launchd reales) y sin preguntarle nombres
# a Herdr ni a tmux. El 2026-12-04 una versión a medias de este test cargó el servicio en el launchd real y dejó
# procesos wa_notify.py sueltos (lanzados por una función: el kill mataba la subshell, no el Python).
set -u
HERE="$(cd "$(dirname "$0")" && pwd)"; ROOT="$(dirname "$HERE")"
TMP=$(cd "$(mktemp -d)" && pwd -P)
unset TMUX TMUX_PANE BK_BACKEND KAPSO_API_KEY KAPSO_PHONE_NUMBER_ID WA_TO
export HOME="$TMP/home"; mkdir -p "$HOME"
export WA_STATE_DIR="$TMP/agents" WA_CONFIG="$TMP/whatsapp.json" WA_NO_NAMES=1 WA_INTERVAL=0.2
mkdir -p "$WA_STATE_DIR" "$TMP/fake"
printf '#!/bin/sh\necho "$*" >> "%s/security.log"\nexit 44\n' "$TMP" >"$TMP/fake/security"
# launchctl falso: anota lo que le piden; bootstrap/bootout prenden y apagan un "cargado" que print informa con un PID
cat >"$TMP/fake/launchctl" <<EOF
#!/bin/sh
echo "\$*" >> "$TMP/launchctl.log"
case "\$1" in
  bootstrap) touch "$TMP/loaded" ;;
  bootout)   [ -f "$TMP/loaded" ] || exit 3; rm -f "$TMP/loaded" ;;
  print)     [ -f "$TMP/loaded" ] || exit 113; printf '\tstate = running\n\tpid = 4242\n' ;;
esac
EOF
chmod +x "$TMP/fake/security" "$TMP/fake/launchctl"
export PATH="$TMP/fake:$PATH"
if [ "$(command -v launchctl)" != "$TMP/fake/launchctl" ] || [ "$(command -v security)" != "$TMP/fake/security" ]; then
  echo "Bail out! launchctl o security no son los falsos"; rm -rf "$TMP"; exit 1
fi
PIDS=()
cleanup() { local p; for p in "${PIDS[@]:-}"; do [ -n "$p" ] && kill "$p" 2>/dev/null; done; rm -rf "$TMP"; }
trap cleanup EXIT
N=0; FAILED=0
check_eq() { N=$((N+1)); if [ "$1" = "$2" ]; then echo "ok $N - $3"; else echo "not ok $N - $3 (got '$1', want '$2')"; FAILED=$((FAILED+1)); fi; }
bk() { "$ROOT/bin/bk" "$@" 2>&1 | sed 's/\x1b\[[0-9;]*m//g'; }
wa() { python3 "$ROOT/lib/wa_notify.py" "$@" 2>&1; }
nap() { python3 -c "import time; time.sleep($1)"; }
alive() { ps -p "$1" >/dev/null 2>&1 && echo vivo || echo muerto; }
# gone <pid>: espera hasta 3 s a que muera (nunca más: con wait, un bk que no lo mata colgaba el test)
gone() { local i; for i in $(seq 15); do ps -p "$1" >/dev/null 2>&1 || break; nap 0.2; done; alive "$1"; }
put() { printf '{"pane":"%s","state":"%s","cwd":"%s"}' "$2" "$3" "$4" >"$WA_STATE_DIR/$1.json"; }

# configuración
check_eq "$(wa check | grep -c 'falta: phone_number_id')" "1" "check: sin configuración dice qué falta"
check_eq "$(wa check | grep -c 'bk wa key')" "1" "check: sin clave (el llavero falso no la tiene) pide bk wa key"
bk wa setup 597907523413541 "+54 9 387 111-2222" >/dev/null
check_eq "$(python3 -c "import json; c=json.load(open('$WA_CONFIG')); print(c['phone_number_id'], c['to'])")" \
  "597907523413541 5493871112222" "setup: guarda el id y el número solo con dígitos"
check_eq "$(KAPSO_API_KEY=secreto123 wa check)" "listo: avisa a +5493871112222 desde 597907523413541" "check: completo, sin mostrar la clave"
check_eq "$(bk wa on | grep -c 'falta')" "1" "on: sin clave no arranca"
check_eq "$(grep -c . "$TMP/launchctl.log" 2>/dev/null || echo 0)" "0" "on: sin clave no toca launchd"

# vigilar: en dry-run, juntando 1 s. Python directo (no por wa()): así $! es el proceso que hay que matar.
export WA_DRY_RUN=1
python3 -c "import json; p='$WA_CONFIG'; c=json.load(open(p)); c['batch_s']=1; json.dump(c, open(p,'w'))"
put s1 t1 done /x/abra
put s2 t2 working /x/barrilete-kit-wt/feat-a
put s5 t5 idle /x/quieto
python3 "$ROOT/lib/wa_notify.py" run >"$TMP/out.txt" 2>&1 &
run_pid=$!; disown; PIDS+=("$run_pid")   # disown: sin "Terminated" en la salida
nap 0.6
put s2 t2 waiting /x/barrilete-kit-wt/feat-a
put s5 t5 working /x/quieto   # pasa a trabajando y se queda: no tiene que aparecer
put s3 t3 working /x/kit
echo 'roto{' >"$WA_STATE_DIR/s4.json"
nap 0.3
put s3 t3 error /x/kit
nap 1.8
put s3 t3 error /x/kit      # mismo estado: no repite
nap 1.5
kill "$run_pid"
check_eq "$(gone "$run_pid")" "muerto" "run: el kill del test lo para (no quedan sueltos)"
check_eq "$(grep -c '\[dry-run\]' "$TMP/out.txt")" "1" "run: dos cambios seguidos van en un solo mensaje"
check_eq "$(grep -c '⏸ espera permiso: barrilete-kit#feat-a' "$TMP/out.txt")" "1" "run: espera permiso, con el proyecto del worktree"
check_eq "$(grep -c '❌ falló: kit' "$TMP/out.txt")" "1" "run: el error del otro agente en el mismo mensaje"
check_eq "$(grep -c 'abra' "$TMP/out.txt")" "0" "run: lo que ya estaba al arrancar no se avisa"
check_eq "$(grep -c 'quieto' "$TMP/out.txt")" "0" "run: trabajando no se avisa"

# bk wa on/off: un LaunchAgent (launchctl falso). Uno suelto de antes (nohup + PID) se para al prender.
PL="$HOME/Library/LaunchAgents/com.barrilete.bk-wa.plist"
python3 "$ROOT/lib/wa_notify.py" run >/dev/null 2>&1 &
legacy=$!; disown; PIDS+=("$legacy")
mkdir -p "$HOME/.cache/bk"; echo "$legacy" >"$HOME/.cache/bk/wa_notify.pid"
nap 0.3
check_eq "$(bk wa status | tail -1)" "corriendo suelto (PID $legacy, de antes de launchd): bk wa on lo pasa a launchd" "status: ve el suelto de antes"
check_eq "$(KAPSO_API_KEY=secreto123 bk wa on | grep -c 'arrancan solos')" "1" "on: lo prende en launchd"
check_eq "$(gone "$legacy")" "muerto" "on: para el suelto de antes"
check_eq "$(grep -c "^bootstrap gui/$(id -u) $PL\$" "$TMP/launchctl.log")" "1" "on: bootstrap del plist en gui/<uid>"
args=$(python3 -c "import plistlib; d=plistlib.load(open('$PL','rb')); print(d['Label'], d['ProgramArguments'][1:], d['RunAtLoad'], d['KeepAlive'])")
check_eq "$args" "com.barrilete.bk-wa ['$ROOT/lib/wa_notify.py', 'run'] True True" "plist: corre wa_notify.py run al entrar y si se cae"
check_eq "$(grep -c secreto123 "$PL")" "0" "plist: no lleva la clave"
check_eq "$(bk wa status | tail -1)" "corriendo (launchd, PID 4242)" "status: el PID que da launchd"
bk wa on >/dev/null
check_eq "$(grep -c '^bootstrap' "$TMP/launchctl.log") $([ -f "$TMP/loaded" ] && echo cargado)" "2 cargado" "on otra vez: lo recarga, no lo duplica"
check_eq "$(bk wa off | grep -c 'apagados')" "1" "off: lo saca de launchd"
check_eq "$([ -f "$PL" ] && echo está || echo no) $([ -f "$TMP/loaded" ] && echo cargado || echo descargado)" "no descargado" "off: borra el plist"
check_eq "$(bk wa status | tail -1)" "apagado" "status: apagado"
echo 999999 >"$HOME/.cache/bk/wa_notify.pid"
check_eq "$(bk wa off | grep -c 'no estaban prendidos')" "1" "off: un PID que no es de wa_notify no se mata"
check_eq "$(grep -c 'find-generic-password -s bk-kapso' "$TMP/security.log")" "$(grep -c . "$TMP/security.log")" "llavero: solo se busca bk-kapso"

echo "1..$N"
[ "$FAILED" -eq 0 ]
