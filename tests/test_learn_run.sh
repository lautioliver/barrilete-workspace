#!/usr/bin/env bash
# bk learn --run <id> y bk lessons (ws#76): una corrida por id (idempotente), un lock contra corridas a la vez,
# lecciones que nacen `proposed` con su corrida, y aceptar/retirar solo desde una terminal humana.
# Todo en un HOME y un vault de prueba: no toca tu vault, tu caché ni tu estado.
set -u
HERE="$(cd "$(dirname "$0")" && pwd)"; ROOT="$(dirname "$HERE")"
TMP=$(cd "$(mktemp -d)" && pwd -P)
cleanup() { jobs -p | xargs kill 2>/dev/null; rm -rf "$TMP"; }
# shellcheck disable=SC1091  # tap.sh se carga en tiempo de ejecución
. "$ROOT/scripts/agents/tap.sh"
tap_begin "tests/test_learn_run.sh"
tap_at_exit cleanup
export HOME="$TMP/home"; mkdir -p "$HOME"
export BARRILETE_VAULT="$TMP/vault"; AG="$BARRILETE_VAULT/agents"; mkdir -p "$AG/data" "$AG/lessons"
export BK_LEARN_STATE="$TMP/learn-state.json" BK_LEARN_DIR="$TMP/learn" BK_BACKEND=tmux
export GIT_CONFIG_GLOBAL=/dev/null GIT_CONFIG_NOSYSTEM=1 GIT_ALLOW_PROTOCOL=file
unset TMUX BK_TASK_DIR BK_RUN_ID BK_LEASE_ID BK_HUMAN
ok()  { tap_ok "$1"; }
bad() { tap_fail "$1" "${2:-}"; }
check_eq() { local r=0; [ "$1" = "$2" ] || r=1; tap_check "$r" "$3" "got '$1', want '$2'"; }   # el id es el tercer argumento, literal
has() { local r=0; case "$1" in *"$2"*) ;; *) r=1 ;; esac; tap_check "$r" "$3" "no está «$2» en «$1»"; }
hasnt() { local r=0; case "$1" in *"$2"*) r=1 ;; esac; tap_check "$r" "$3" "está «$2» en «$1»"; }
learn() { python3 "$ROOT/lib/learn.py" "$@" 2>&1; }
lessons_py() { python3 "$ROOT/lib/lessons.py" "$@" 2>&1; }
L="$AG/lessons/verificación-fallida-redsh-falla.md"

# Tres desvíos iguales hoy: el patrón (≥3 en 14 días) propone una lección
DAY=$(date +%Y-%m-%d); MONTH=${DAY%-*}
add_events() {  # cantidad
  python3 - "$AG/data/events-$MONTH.jsonl" "$1" "$DAY" <<'PY'
import json, sys
path, n, day = sys.argv[1], int(sys.argv[2]), sys.argv[3]
with open(path, "a") as f:
    for i in range(n):
        f.write(json.dumps({"type": "verify_fail", "sig": "red.sh falla", "project": "demo", "day": day,
                            "ts": f"{day}T10:0{i}:00Z", "model": "claude-sonnet-5-5", "role": "implementer",
                            "session": f"s{i}", "detail": "red.sh terminó con error"}) + "\n")
PY
}
add_events 3
SEED='{"offsets": {}, "model": {}, "tools": {}, "plan": {}}'   # sin estado, learn reconstruye y borra los eventos
printf '%s' "$SEED" >"$BK_LEARN_STATE"

# --- identidad e idempotencia
out=$(learn --run 20991231-2359)
if [ -f "$L" ]; then ok "la corrida propone la lección del patrón"; else bad "la corrida propone la lección del patrón" "$out"; fi
has "$(cat "$L" 2>/dev/null)" "status: proposed" "la lección nace proposed"
has "$(cat "$L" 2>/dev/null)" "run: 20991231-2359" "la lección dice de qué corrida salió"
has "$(cat "$L" 2>/dev/null)" "origin: auto" "la lección dice que la propuso learn"
if [ -f "$BK_LEARN_DIR/runs/20991231-2359.json" ]; then ok "la corrida deja su marca"; else bad "la corrida deja su marca"; fi
rm -f "$L"
out=$(learn --run 20991231-2359)
has "$out" "ya corrió" "repetir la misma corrida avisa que ya corrió"
if [ -e "$L" ]; then bad "repetir la misma corrida no hace nada" "recreó la lección"; else ok "repetir la misma corrida no hace nada"; fi

# --- id inválido
for bad_id in "../x" "a b" "" ; do
  rc=0; (trap - ERR; learn --run "$bad_id" >/dev/null) || rc=$?
  check_eq "$rc:$bad_id" "2:$bad_id" "un id de corrida inválido sale con 2"
done
rc=0; (trap - ERR; learn --run >/dev/null) || rc=$?; check_eq "$rc" 2 "--run sin id sale con 2"
check_eq "$({ find "$BK_LEARN_DIR/runs" -name '*.json' 2>/dev/null || true; } | wc -l | tr -d ' ')" 1 "un id inválido no deja marca"

# --- otra corrida no pisa lo propuesto, ni cambia lo que la persona decidió
learn --run r-uno >/dev/null; has "$(cat "$L")" "run: r-uno" "corrida nueva propone la lección otra vez (la anterior se había borrado)"
add_events 1
learn --run r-dos >/dev/null
has "$(cat "$L")" "run: r-uno" "otra corrida no reescribe una lección ya propuesta"
for st in accepted retired; do
  sed -i.bak "s/^status: .*/status: $st/" "$L"; rm -f "$L.bak"
  learn --run "r-$st" >/dev/null
  has "$(cat "$L")" "status: $st" "learn no cambia una lección ya decidida"
done
check_eq "$(find "$AG/lessons" -type f | wc -l | tr -d ' ')" 1 "learn no vuelve a proponer lo ya decidido"
sed -i.bak "s/^status: .*/status: proposed/" "$L"; rm -f "$L.bak"

# --- concurrencia: con el lock tomado, learn no corre ni pierde nada
mkdir -p "$BK_LEARN_DIR"
python3 -c '
import fcntl, sys, time
f = open(sys.argv[1], "w"); fcntl.flock(f, fcntl.LOCK_EX); print("listo", flush=True); time.sleep(30)' "$BK_LEARN_DIR/lock" >"$TMP/holder" &
for _ in $(seq 50); do grep -q listo "$TMP/holder" && break; sleep 0.1; done
rm -f "$BK_LEARN_STATE"   # si learn lo toca con el lock tomado, reaparece
rc=0; out=$(trap - ERR; learn --run r-ocupada) || rc=$?
check_eq "$rc" 0 "con otra corrida en curso, learn sale con 0"
has "$out" "en curso" "con otra corrida en curso, avisa"
if [ -f "$BK_LEARN_DIR/runs/r-ocupada.json" ]; then bad "con el lock tomado no deja marca"; else ok "con el lock tomado no deja marca"; fi
if [ -f "$BK_LEARN_STATE" ]; then bad "con el lock tomado no toca el estado"; else ok "con el lock tomado no toca el estado"; fi
rc=0; out=$(trap - ERR; python3 -c '
import sys; sys.path.insert(0, sys.argv[1]); import lessons
sys.exit(lessons.main(["accept", "x", "--rule", "r"], guard=lambda: None, wait=0.3))' "$ROOT/lib" 2>&1) || rc=$?
check_eq "$rc" 1 "accept espera el lock y, si no llega, falla"
has "$out" "ocupad" "accept con el lock tomado lo dice"
kill %1 2>/dev/null; wait 2>/dev/null
printf '%s' "$SEED" >"$BK_LEARN_STATE"; rm -f "$BK_LEARN_STATE"; printf '%s' "$SEED" >"$BK_LEARN_STATE"
learn --run r-libre >/dev/null
if [ -f "$BK_LEARN_DIR/runs/r-libre.json" ]; then ok "soltado el lock, learn corre"; else bad "soltado el lock, learn corre"; fi

# --- la línea de resultado que lee el orquestador, y BK_RUN_ID que no cuenta como corrida
out=$(learn --run r-res)
r=0; case "$out" in *"resultado: corrida r-res"*) ;; *) r=1 ;; esac; tap_check "$r" "con corrida, learn termina con una línea de resultado" "no está «resultado: corrida r-res»"
out=$(learn --run r-res)
r=0; case "$out" in *"resultado: corrida r-res · ya corrió"*) ;; *) r=1 ;; esac; tap_check "$r" "repetir el id dice en el resultado que ya corrió" "no está «resultado: corrida r-res · ya corrió»"
UUID=0b5c6a52-3f1e-4c3d-9a8e-2f7d1c4b6e90   # lo que pone el supervisor (lib/supervisor_launch.py)
out=$(BK_RUN_ID=$UUID learn --run de-flag)
if [ -f "$BK_LEARN_DIR/runs/de-flag.json" ] && [ ! -f "$BK_LEARN_DIR/runs/$UUID.json" ]; then tap_ok "--run gana sobre BK_RUN_ID"; else tap_fail "--run gana sobre BK_RUN_ID" "$out"; fi
for env_id in "$UUID" "a/b"; do
  before=$(find "$BK_LEARN_DIR/runs" -name '*.json' | wc -l | tr -d ' ')
  out=$(BK_RUN_ID="$env_id" learn); rc=$?
  now=$(find "$BK_LEARN_DIR/runs" -name '*.json' | wc -l | tr -d ' ')
  r=0; [ "$rc:$now" = "0:$before" ] || r=1; tap_check "$r" "sin --run, BK_RUN_ID=$env_id no es corrida: learn corre como manual, sin marca" "got '$rc:$now', want '0:$before'"
  r=0; case "$out" in *"resultado:"*) r=1 ;; esac; tap_check "$r" "sin --run (BK_RUN_ID=$env_id) no hay línea de resultado" "está «resultado:»"
done
rm -f "$L"
out=$(learn --run r-novedad)
r=0; case "$out" in *"resultado: corrida r-novedad · 1 propuesta nueva"*) ;; *) r=1 ;; esac; tap_check "$r" "el resultado cuenta las propuestas nuevas" "no está «resultado: corrida r-novedad · 1 propuesta nueva»"
r=0; case "$out" in *"verificación-fallida-redsh-falla"*) ;; *) r=1 ;; esac; tap_check "$r" "el resultado dice cuáles son" "no está «verificación-fallida-redsh-falla»"
out=$(learn --run r-quieta)
r=0; case "$out" in *"resultado: corrida r-quieta · sin novedades"*) ;; *) r=1 ;; esac; tap_check "$r" "si no pasó nada, el resultado dice sin novedades" "no está «resultado: corrida r-quieta · sin novedades»"
rm -f "$BK_LEARN_DIR/runs/r-quieta.json"
python3 -c '
import fcntl, sys, time
f = open(sys.argv[1], "w"); fcntl.flock(f, fcntl.LOCK_EX); print("listo", flush=True); time.sleep(30)' "$BK_LEARN_DIR/lock" >"$TMP/holder2" &
HP2=$!
for _ in $(seq 50); do grep -q listo "$TMP/holder2" && break; sleep 0.1; done
out=$(learn --run r-quieta)
r=0; case "$out" in *"resultado: corrida r-quieta · no corrió"*) ;; *) r=1 ;; esac; tap_check "$r" "con el lock tomado el resultado dice que no corrió" "no está «resultado: corrida r-quieta · no corrió»"
kill "$HP2" 2>/dev/null || true; wait "$HP2" 2>/dev/null || true

# --- bk lessons: bandeja
out=$(trap - ERR; lessons_py) || true
has "$out" "verificación-fallida-redsh-falla" "lessons lista la propuesta"
r=0; case "$out" in *"r-novedad"*) ;; *) r=1 ;; esac; tap_check "$r" "lessons dice de qué corrida salió" "no está r-novedad"
out=$(trap - ERR; lessons_py show verificación-fallida-redsh-falla) || true
has "$out" "Regla para los agentes" "show muestra la lección"
echo SECRETO >"$AG/fuera.md"   # existe, pero fuera de lessons/
rc=0; out=$(trap - ERR; lessons_py show ../fuera) || rc=$?
check_eq "$rc" 1 "show no sale del directorio de lecciones"
hasnt "$out" SECRETO "show no muestra un archivo de afuera"

# --- aceptar y retirar: solo humano, con la regla
guard_ok='lambda: None'
run_l() { python3 -c '
import sys; sys.path.insert(0, sys.argv[1]); import lessons
sys.exit(lessons.main(sys.argv[2:], guard='"$guard_ok"'))' "$ROOT/lib" "$@" 2>&1; }
rc=0; out=$(trap - ERR; run_l accept verificación-fallida-redsh-falla) || rc=$?
check_eq "$rc" 1 "accept sin regla falla"
has "$(cat "$L")" "status: proposed" "accept sin regla deja proposed"
has "$(trap - ERR; run_l accept inexistente --rule x)" "no existe" "accept de una lección que no existe lo dice"
guard_ok='lambda: "the command was invoked from an agent session"'
rc=0; out=$(trap - ERR; run_l accept verificación-fallida-redsh-falla --rule "Corré red.sh antes del PR.") || rc=$?
check_eq "$rc" 1 "accept desde un agente falla"
has "$(cat "$L")" "status: proposed" "accept desde un agente deja proposed"
rc=0; out=$(trap - ERR; run_l retire verificación-fallida-redsh-falla) || rc=$?
check_eq "$rc" 1 "retire desde un agente falla"
has "$(cat "$L")" "status: proposed" "retire desde un agente deja proposed"
rc=0; out=$(trap - ERR; BK_TASK_DIR="$TMP" "$ROOT/bin/bk" lessons accept verificación-fallida-redsh-falla --rule "x" 2>&1) || rc=$?
check_eq "$rc" 1 "bk lessons accept dentro de una tarea bk falla"
has "$(cat "$L")" "status: proposed" "bk lessons accept dentro de una tarea deja proposed"
# si no se puede verificar quién llama, no se decide (falla cerrado)
guard_ok='(_ for _ in ()).throw(RuntimeError("sin ps"))'
guard_ok="lambda: ${guard_ok}"
rc=0; out=$(trap - ERR; run_l accept verificación-fallida-redsh-falla --rule "x") || rc=$?
check_eq "$rc" 1 "accept sin poder verificar al que llama falla"
has "$(cat "$L")" "status: proposed" "accept sin poder verificar al que llama deja proposed"
guard_ok='lambda: None'
rc=0; out=$(trap - ERR; BK_HUMAN=lau run_l accept verificación-fallida-redsh-falla --rule "Corré red.sh antes del PR.") || rc=$?
check_eq "$rc:$out" "0:$out" "accept humano con regla anda"
has "$(cat "$L")" "status: accepted" "accept pone accepted"
has "$(cat "$L")" "accepted_by: lau" "accept deja quién"
has "$(cat "$L")" "Corré red.sh antes del PR." "accept deja la regla en la lección"
has "$(cat "$AG/INDEX.md")" "Corré red.sh antes del PR." "accept rehace INDEX.md"
rc=0; out=$(trap - ERR; run_l accept verificación-fallida-redsh-falla --rule "otra") || rc=$?
check_eq "$rc" 1 "accept de una que ya no es proposed falla"
rc=0; out=$(trap - ERR; run_l retire verificación-fallida-redsh-falla) || rc=$?
check_eq "$rc" 0 "retire anda"
has "$(cat "$L")" "status: retired" "retire pone retired"
hasnt "$(cat "$AG/INDEX.md")" "Corré red.sh antes del PR." "retire saca la regla de INDEX.md"
learn --run r-final >/dev/null
has "$(cat "$L")" "status: retired" "después de retirar, learn la deja retirada"
check_eq "$(find "$AG/lessons" -type f | wc -l | tr -d ' ')" 1 "después de retirar, learn no la vuelve a proponer"

# --- el skill de /orchestrate lo corre al final, una vez
has "$(cat "$ROOT/.claude/skills/orchestrate/SKILL.md")" 'bk learn --run' "/orchestrate corre bk learn --run al terminar"
r=0; grep -qF "sin preguntar" "$ROOT/.claude/skills/orchestrate/SKILL.md" || r=1; tap_check "$r" "/orchestrate lo corre solo, sin preguntar" "falta «sin preguntar» en el skill"
r=0; grep -qF "resultado:" "$ROOT/.claude/skills/orchestrate/SKILL.md" || r=1; tap_check "$r" "/orchestrate reporta la línea de resultado" "falta «resultado:» en el skill"

r=0; grep -qF "terminal aparte" "$ROOT/.claude/skills/orchestrate/SKILL.md" || r=1; tap_check "$r" "/orchestrate dice que revisar las propuestas se hace en una terminal aparte" "falta «terminal aparte» en el skill"
r=0; grep -qF "terminal aparte" "$ROOT/README.md" || r=1; tap_check "$r" "el README dice que accept y retire van en una terminal aparte" "falta «terminal aparte» en el README"

tap_done
