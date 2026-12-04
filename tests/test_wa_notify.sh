#!/usr/bin/env bash
# bk wa / lib/wa_notify.py: avisos por WhatsApp. Todo en una carpeta temporal y en dry-run (no manda nada a Kapso),
# con un `security` falso en el PATH (no lee ni escribe el llavero real) y sin preguntarle nombres a Herdr ni a tmux.
set -u
HERE="$(cd "$(dirname "$0")" && pwd)"; ROOT="$(dirname "$HERE")"
TMP=$(cd "$(mktemp -d)" && pwd -P)
unset TMUX TMUX_PANE BK_BACKEND KAPSO_API_KEY KAPSO_PHONE_NUMBER_ID WA_TO
export HOME="$TMP/home"; mkdir -p "$HOME"
export WA_STATE_DIR="$TMP/agents" WA_CONFIG="$TMP/whatsapp.json" WA_NO_NAMES=1 WA_INTERVAL=0.2
mkdir -p "$WA_STATE_DIR" "$TMP/fake"
printf '#!/bin/sh\necho "$*" >> "%s/security.log"\nexit 44\n' "$TMP" >"$TMP/fake/security"; chmod +x "$TMP/fake/security"
export PATH="$TMP/fake:$PATH"
BGPID=""
cleanup() { [ -n "$BGPID" ] && kill "$BGPID" 2>/dev/null; bk wa off >/dev/null 2>&1; rm -rf "$TMP"; }
trap cleanup EXIT
N=0; FAILED=0
check_eq() { N=$((N+1)); if [ "$1" = "$2" ]; then echo "ok $N - $3"; else echo "not ok $N - $3 (got '$1', want '$2')"; FAILED=$((FAILED+1)); fi; }
bk() { "$ROOT/bin/bk" "$@" 2>&1 | sed 's/\x1b\[[0-9;]*m//g'; }
wa() { python3 "$ROOT/lib/wa_notify.py" "$@" 2>&1; }
nap() { python3 -c "import time; time.sleep($1)"; }
put() { printf '{"pane":"%s","state":"%s","cwd":"%s"}' "$2" "$3" "$4" >"$WA_STATE_DIR/$1.json"; }

# configuración
check_eq "$(wa check | grep -c 'falta: phone_number_id')" "1" "check: sin configuración dice qué falta"
check_eq "$(wa check | grep -c 'bk wa key')" "1" "check: sin clave (el llavero falso no la tiene) pide bk wa key"
bk wa setup 597907523413541 "+54 9 387 111-2222" >/dev/null
check_eq "$(python3 -c "import json; c=json.load(open('$WA_CONFIG')); print(c['phone_number_id'], c['to'])")" \
  "597907523413541 5493871112222" "setup: guarda el id y el número solo con dígitos"
check_eq "$(KAPSO_API_KEY=secreto123 wa check)" "listo: avisa a +5493871112222 desde 597907523413541" "check: completo, sin mostrar la clave"
check_eq "$(bk wa on | grep -c 'falta')" "1" "on: sin clave no arranca"

# vigilar: en dry-run, juntando 1 s
export WA_DRY_RUN=1
python3 -c "import json; p='$WA_CONFIG'; c=json.load(open(p)); c['batch_s']=1; json.dump(c, open(p,'w'))"
put s1 t1 done /x/abra
put s2 t2 working /x/barrilete-kit-wt/feat-a
put s5 t5 idle /x/quieto
wa run >"$TMP/out.txt" &
BGPID=$!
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
kill "$BGPID"; wait "$BGPID" 2>/dev/null; BGPID=""
sent=$(grep -c '\[dry-run\]' "$TMP/out.txt")
check_eq "$sent" "1" "run: dos cambios seguidos van en un solo mensaje"
check_eq "$(grep -c '⏸ espera permiso: barrilete-kit#feat-a' "$TMP/out.txt")" "1" "run: espera permiso, con el proyecto del worktree"
check_eq "$(grep -c '❌ falló: kit' "$TMP/out.txt")" "1" "run: el error del otro agente en el mismo mensaje"
check_eq "$(grep -c 'abra' "$TMP/out.txt")" "0" "run: lo que ya estaba al arrancar no se avisa"
check_eq "$(grep -c 'quieto' "$TMP/out.txt")" "0" "run: trabajando no se avisa"

# bk wa on/off: segundo plano con PID propio
check_eq "$(bk wa on | grep -c 'prendidos')" "1" "on: arranca en segundo plano"
pid=$(cat "$HOME/.cache/bk/wa_notify.pid")
check_eq "$(bk wa on | grep -c 'ya está corriendo')" "1" "on: no lanza dos"
check_eq "$(bk wa status | tail -1)" "corriendo (PID $pid)" "status: dice el PID"
bk wa off >/dev/null
nap 0.3
check_eq "$(ps -p "$pid" >/dev/null 2>&1 && echo vivo || echo muerto)" "muerto" "off: lo para"
echo 999999 >"$HOME/.cache/bk/wa_notify.pid"
check_eq "$(bk wa off | grep -c 'no estaba corriendo')" "1" "off: un PID que no es de wa_notify no se mata"
check_eq "$(grep -c 'find-generic-password -s bk-kapso' "$TMP/security.log")" "$(grep -c . "$TMP/security.log")" "llavero: solo se busca bk-kapso"

echo "1..$N"
[ "$FAILED" -eq 0 ]
