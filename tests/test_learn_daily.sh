#!/usr/bin/env bash
# La revisión diaria de lecciones (ws#94): `bk learn --daily` corre una vez por día, `bk monitor` la lanza al abrirse
# y el detector no propone lo que ya cubre un guardrail, una falla esperada ni un «¿trabado?» (ws#98).
# Todo en un HOME y un vault de prueba: no toca tu vault, tu caché ni tu estado.
set -u
HERE="$(cd "$(dirname "$0")" && pwd)"; ROOT="$(dirname "$HERE")"
TMP=$(cd "$(mktemp -d)" && pwd -P)
cleanup() { jobs -p | xargs kill 2>/dev/null; rm -rf "$TMP"; }
# shellcheck disable=SC1091  # tap.sh se carga en tiempo de ejecución
. "$ROOT/scripts/agents/tap.sh"
tap_begin "tests/test_learn_daily.sh"
tap_at_exit cleanup
export HOME="$TMP/home"; mkdir -p "$HOME"
export BARRILETE_VAULT="$TMP/vault"; AG="$BARRILETE_VAULT/agents"; mkdir -p "$AG/data" "$AG/lessons"
export BK_LEARN_STATE="$TMP/learn-state.json" BK_LEARN_DIR="$TMP/learn" BK_BACKEND=tmux BK_CACHE_DIR="$TMP/cache"
export GIT_CONFIG_GLOBAL=/dev/null GIT_CONFIG_NOSYSTEM=1 GIT_ALLOW_PROTOCOL=file
unset TMUX BK_TASK_DIR BK_RUN_ID BK_LEASE_ID BK_HUMAN BK_LEARN_DAILY_OFF
check_eq() { local r=0; [ "$1" = "$2" ] || r=1; tap_check "$r" "$3" "got '$1', want '$2'"; }
has() { local r=0; case "$1" in *"$2"*) ;; *) r=1 ;; esac; tap_check "$r" "$3" "no está «$2» en «$1»"; }
learn() { python3 "$ROOT/lib/learn.py" "$@" 2>&1; }
DAY=$(date +%Y-%m-%d); MONTH=${DAY%-*}
SEED='{"offsets": {}, "model": {}, "tools": {}, "plan": {}}'   # sin estado, learn reconstruye y borra los eventos
add_events() {  # tipo firma cantidad [proyecto]: n desvíos iguales hoy (en «demo» si no se dice)
  python3 - "$AG/data/events-$MONTH.jsonl" "$1" "$2" "$3" "$DAY" "${4:-demo}" <<'PY'
import json, sys
path, typ, sig, n, day, proj = sys.argv[1], sys.argv[2], sys.argv[3], int(sys.argv[4]), sys.argv[5], sys.argv[6]
with open(path, "a") as f:
    for i in range(n):
        f.write(json.dumps({"type": typ, "sig": sig, "project": proj, "day": day, "ts": f"{day}T10:0{i}:00Z",
                            "model": "claude-sonnet-5-5", "role": "implementer", "session": f"s{i}",
                            "detail": "x"}) + "\n")
PY
}
fresh() { rm -rf "$AG/lessons" "$BK_LEARN_DIR"; mkdir -p "$AG/lessons"; rm -f "$AG/data/events-"*.jsonl; printf '%s' "$SEED" >"$BK_LEARN_STATE"; }
lecciones() { find "$AG/lessons" -name '*.md' | wc -l | tr -d ' '; }

# --- el filtro: ruido que ya cubre otra cosa se cuenta en patterns.md pero no se propone
fresh
for t in guardrail_block hook_block verify_fail loop; do add_events "$t" "firma-$t" 4; done
add_events contract_escalate "se propone" 3   # el control: un tipo que sí se propone
learn >/dev/null
check_eq "$(lecciones)" "1" "solo se propone el tipo que no es ruido (guardrail, hook, verify y loop no)"
check_eq "$(ls "$AG/lessons")" "escaló-se-propone.md" "la lección que queda es la del control"
has "$(cat "$AG/patterns.md")" "firma-guardrail_block" "el ruido sigue contado en patterns.md"
has "$(cat "$AG/patterns.md")" "firma-verify_fail" "una falla esperada sigue contada en patterns.md"

# --- «trabado» y las barandas reales (ws#98): no enseñan nada; se cuentan en patterns.md pero no se proponen,
# en ningún proyecto. Un hallazgo de review sí
fresh
for p in abra-12 abra-34 abra-37; do add_events stale_grave "¿trabado?" 4 "$p"; done
# Las firmas de baranda de la bandeja del 2026-11-30, tal cual. Van en un archivo porque la de tmux, escrita en un
# comando, la frena la baranda de tmux (lib/tmux_guard.py) cuando un agente corre o edita el test
BARANDAS="$HERE/fixtures/learn_barandas.txt"
while IFS= read -r sig; do add_events guardrail_block "$sig" 4 abra; done <"$BARANDAS"
add_events review_finding "ci-claim" 3
learn >/dev/null
names="" pat=""   # los asigna tap_run (por nombre)
tap_run names 0 ls "$AG/lessons"
r=0; [ "$names" = "hallazgo-de-review-ci-claim.md" ] || r=1
tap_check "$r" "trabado no se propone y un hallazgo de review sí" "lecciones: $names"
tap_run pat 0 cat "$AG/patterns.md"
r=0; case "$pat" in *"| trabado | ¿trabado? |"*) ;; *) r=1 ;; esac
tap_check "$r" "trabado sigue contado en patterns.md" "$pat"
n=0; while IFS= read -r sig; do case "$pat" in *"| baranda | $sig | abra |"*) n=$((n+1)) ;; esac; done <"$BARANDAS"
r=0; [ "$n" = 5 ] || r=1
tap_check "$r" "las cinco barandas de la bandeja siguen contadas en patterns.md" "contadas: $n de 5"

# --- --daily: una vez por día, con su marca
fresh; add_events contract_escalate "diaria" 3
out=$(learn --daily)
has "$out" "revisión diaria $DAY: 1 propuestas nuevas" "la diaria dice qué dejó"
check_eq "$(lecciones)" "1" "la diaria propone la lección"
check_eq "$(python3 -c "import json,sys; print(json.load(open(sys.argv[1]))['day'])" "$BK_LEARN_DIR/daily.json")" "$DAY" "la diaria deja la marca de hoy"
rm -f "$AG/lessons/"*.md
out=$(learn --daily)
has "$out" "ya corrió" "la segunda diaria del día avisa que ya corrió"
check_eq "$(lecciones)" "0" "la segunda diaria del día no hace nada"
# una marca de ayer no cuenta; una ilegible tampoco
printf '{"day": "2000-01-01"}' >"$BK_LEARN_DIR/daily.json"
learn --daily >/dev/null
check_eq "$(lecciones)" "1" "con la marca de otro día, la diaria corre"
printf 'basura' >"$BK_LEARN_DIR/daily.json"; rm -f "$AG/lessons/"*.md
learn --daily >/dev/null
check_eq "$(lecciones)" "1" "con una marca ilegible, la diaria corre"
# sin --daily no hay marca
rm -f "$BK_LEARN_DIR/daily.json"; learn >/dev/null
if [ -e "$BK_LEARN_DIR/daily.json" ]; then tap_fail "sin --daily no se deja marca" ""; else tap_ok "sin --daily no se deja marca"; fi
# --daily y --run no van juntos
rc=0; (trap - ERR; learn --daily --run r-x >/dev/null) || rc=$?
check_eq "$rc" "1" "--daily con --run sale con error"
if [ -e "$BK_LEARN_DIR/runs/r-x.json" ]; then tap_fail "--daily con --run no corre" ""; else tap_ok "--daily con --run no corre"; fi

# --- bk monitor la lanza al abrirse, una vez por día (bk falso: no corre el learn de verdad)
FAKE="$TMP/bk-falso"; printf '#!/bin/sh\necho "$@" >> "%s/llamadas"\n' "$TMP" >"$FAKE"; chmod +x "$FAKE"
lanzar() { PYTHONPATH="$ROOT/lib" python3 -I -c "
import sys; sys.path.insert(0, sys.argv[1]); import monitor
print(monitor.learn_diario(sys.argv[2]))" "$ROOT/lib" "$FAKE"; }
rm -f "$BK_LEARN_DIR/daily.json" "$TMP/llamadas"
check_eq "$(lanzar)" "True" "sin marca de hoy, el monitor lanza la diaria"
for _ in 1 2 3 4 5 6 7 8 9 10; do [ -s "$TMP/llamadas" ] && break; sleep 0.2; done
check_eq "$(cat "$TMP/llamadas" 2>/dev/null)" "learn --daily --quiet" "lanza bk learn --daily --quiet"
printf '{"day": "%s"}' "$DAY" >"$BK_LEARN_DIR/daily.json"; rm -f "$TMP/llamadas"
check_eq "$(lanzar)" "False" "con la marca de hoy, el monitor no la lanza"
sleep 0.5
if [ -e "$TMP/llamadas" ]; then tap_fail "con la marca de hoy no corre nada" "lanzó"; else tap_ok "con la marca de hoy no corre nada"; fi
rm -f "$BK_LEARN_DIR/daily.json"
check_eq "$(BK_LEARN_DAILY_OFF=1 lanzar)" "False" "BK_LEARN_DAILY_OFF la apaga"
# main() del monitor la llama antes de abrir la pantalla (no se abre el monitor: necesita terminal y tmux/Herdr reales;
# se mira el código de main(): la llamada está, antes del bucle de la pantalla)
r=$(python3 -I - "$ROOT/lib/monitor.py" <<'PY'
import ast, sys
tree = ast.parse(open(sys.argv[1], encoding="utf-8").read())
main = next(n for n in tree.body if isinstance(n, ast.FunctionDef) and n.name == "main")
call = loop = None
for n in ast.walk(main):
    if isinstance(n, ast.Call) and getattr(n.func, "id", "") == "learn_diario":
        call = n.lineno
    if isinstance(n, ast.While) and loop is None:
        loop = n.lineno
print("ok" if call and loop and call < loop else f"call={call} loop={loop}")
PY
)
check_eq "$r" "ok" "main() del monitor lanza la diaria antes del bucle de la pantalla"

tap_done
