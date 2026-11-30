#!/usr/bin/env bash
# bk learn y el nombre de cada lección (ws#84): grupos con el mismo tipo y firma en proyectos distintos
# tienen cada uno su archivo, ninguno pisa a otro (ni a una lección que ya estaba), y la corrida nombra
# cada propuesta una sola vez. Todo en un HOME y un vault de prueba: no toca tu vault, tu caché ni tu estado.
set -u
HERE="$(cd "$(dirname "$0")" && pwd)"; ROOT="$(dirname "$HERE")"
TMP=$(cd "$(mktemp -d)" && pwd -P)
cleanup() { rm -rf "$TMP"; }
# shellcheck disable=SC1091  # tap.sh se carga en tiempo de ejecución
. "$ROOT/scripts/agents/tap.sh"
tap_begin "tests/test_learn_names.sh"
tap_at_exit cleanup
export HOME="$TMP/home"; mkdir -p "$HOME"
export BARRILETE_VAULT="$TMP/vault"; AG="$BARRILETE_VAULT/agents"; mkdir -p "$AG/data" "$AG/lessons"
export BK_LEARN_STATE="$TMP/learn-state.json" BK_LEARN_DIR="$TMP/learn" BK_BACKEND=tmux
export GIT_CONFIG_GLOBAL=/dev/null GIT_CONFIG_NOSYSTEM=1
unset TMUX BK_TASK_DIR BK_RUN_ID BK_LEASE_ID BK_HUMAN

DAY=$(date +%Y-%m-%d); MONTH=${DAY%-*}
EVENTS="$AG/data/events-$MONTH.jsonl"
# Tres «¿trabado?» en cada uno de tres proyectos: tres grupos, tres lecciones
cat >"$TMP/seed.py" <<'PY'
import json, sys
path, day = sys.argv[1], sys.argv[2]
with open(path, "a") as f:
    for proj in sys.argv[3:]:
        for i in range(3):
            f.write(json.dumps({"type": "stale_grave", "sig": "¿trabado?", "project": proj, "day": day,
                                "ts": f"{day}T10:0{i}:00Z", "model": "-", "role": "-", "session": f"{proj}-{i}",
                                "detail": "59 min trabajando sin eventos (herramienta: Bash)"}) + "\n")
PY
python3 "$TMP/seed.py" "$EVENTS" "$DAY" abra-12 abra-34 abra-37
printf '%s' '{"offsets": {}, "model": {}, "tools": {}, "plan": {}}' >"$BK_LEARN_STATE"

# Las firmas de las lecciones del vault, una por archivo
cat >"$TMP/sigs.py" <<'PY'
import glob, os, re, sys
for f in sorted(glob.glob(os.path.join(sys.argv[1], "*.md"))):
    m = re.search(r'^signature:\s*"?(.*?)"?\s*$', open(f, encoding="utf-8").read(), re.M)
    print(os.path.basename(f), m.group(1) if m else "-")
PY
# Los nombres repetidos en la lista de propuestas de la marca (vacío si no hay)
cat >"$TMP/dups.py" <<'PY'
import collections, json, sys
props = json.load(open(sys.argv[1])).get("propuestas", [])
print(" ".join(sorted(n for n, c in collections.Counter(props).items() if c > 1)))
PY

out="" sigs="" dups=""   # los asigna tap_run (por nombre)
tap_run out 0 python3 "$ROOT/lib/learn.py" --run r-nombres
run_out=$out
tap_run sigs 0 python3 "$TMP/sigs.py" "$AG/lessons"

n=0; for p in abra-12 abra-34 abra-37; do case "$sigs" in *"stale_grave::¿trabado?::$p"*) n=$((n+1)) ;; esac; done
r=0; [ "$n" = 3 ] || r=1; tap_check "$r" "cada proyecto con la misma firma tiene su propia lección" "firmas: $sigs"

files=$(printf '%s\n' "$sigs" | grep -c .)
r=0; [ "$files" = 3 ] || r=1; tap_check "$r" "ningún grupo pisa el archivo de otro" "archivos: $sigs"

tap_run dups 0 python3 "$TMP/dups.py" "$BK_LEARN_DIR/runs/r-nombres.json"
r=0; [ -z "$dups" ] || r=1; tap_check "$r" "la marca nombra cada propuesta una sola vez" "repetidas: $dups"

line=$(printf '%s\n' "$run_out" | grep '^resultado:')
names=${line#*(}; names=${names%%)*}
rep=$(printf '%s\n' "${names//, /$'\n'}" | sort | uniq -d)
r=0; [[ "$line" == *"3 propuestas nuevas"* && -z "$rep" ]] || r=1; tap_check "$r" "resultado nombra cada propuesta una sola vez" "$line"

named=0; while read -r f sg; do case "$f $sg" in *"${sg##*::}"*".md $sg") named=$((named+1)) ;; esac; done <<<"$sigs"
r=0; [ "$named" = 3 ] || r=1; tap_check "$r" "el nombre de una lección trabada dice su proyecto" "archivos: $sigs"

# Una lección que ya estaba, con el nombre que daría la firma pero de otro grupo, no se pisa
rm -rf "$AG/lessons" "$BK_LEARN_DIR"; mkdir -p "$AG/lessons"
: >"$EVENTS"; python3 "$TMP/seed.py" "$EVENTS" "$DAY" abra-34
printf '%s' '{"offsets": {}, "model": {}, "tools": {}, "plan": {}}' >"$BK_LEARN_STATE"
OLD="$AG/lessons/trabado-abra-34.md"
printf -- '---\nstatus: accepted\ntype: verify_fail\nsignature: "verify_fail::otra::abra-34"\n---\n# a mano\n' >"$OLD"
tap_run out 0 python3 "$ROOT/lib/learn.py" --run r-viejo
old=$(<"$OLD")
[[ "$old" == *"status: accepted"* && "$old" == *"verify_fail::otra::abra-34"* ]]
tap_check $? "learn no pisa una lección que ya estaba con ese nombre" "$old"
tap_run sigs 0 python3 "$TMP/sigs.py" "$AG/lessons"
[[ "$sigs" == *"stale_grave::¿trabado?::abra-34"* ]]
tap_check $? "la lección nueva va a otro archivo si el nombre está tomado" "archivos: $sigs"

# La misma firma de otro tipo en dos proyectos: la segunda lleva su proyecto en el nombre
rm -rf "$AG/lessons" "$BK_LEARN_DIR"; mkdir -p "$AG/lessons"
: >"$EVENTS"
cat >"$TMP/seed2.py" <<'PY2'
import json, sys
path, day = sys.argv[1], sys.argv[2]
with open(path, "a") as f:
    for proj in ("demo-a", "demo-b"):
        for i in range(3):
            f.write(json.dumps({"type": "verify_fail", "sig": "red.sh falla", "project": proj, "day": day,
                                "ts": f"{day}T11:0{i}:00Z", "model": "-", "role": "-", "session": f"{proj}-{i}",
                                "detail": "red.sh terminó con error"}) + "\n")
PY2
python3 "$TMP/seed2.py" "$EVENTS" "$DAY"
printf '%s' '{"offsets": {}, "model": {}, "tools": {}, "plan": {}}' >"$BK_LEARN_STATE"
tap_run out 0 python3 "$ROOT/lib/learn.py" --run r-firma
tap_run sigs 0 python3 "$TMP/sigs.py" "$AG/lessons"
[[ "$sigs" == *"verify_fail::red.sh falla::demo-a"* && "$sigs" == *"verify_fail::red.sh falla::demo-b"* ]]
tap_check $? "la misma firma en dos proyectos deja dos lecciones" "archivos: $sigs"
[[ "$sigs" == *"-demo-b.md verify_fail::red.sh falla::demo-b"* ]]
tap_check $? "la segunda lección con la misma firma lleva su proyecto en el nombre" "archivos: $sigs"

# Un proyecto sin nombre («?», un evento sin cwd) o muy largo: el nombre lo dice y no pasa de 60 caracteres
rm -rf "$AG/lessons" "$BK_LEARN_DIR"; mkdir -p "$AG/lessons"
: >"$EVENTS"
LONG="proyecto-con-un-nombre-larguisimo-que-no-entra-en-sesenta-caracteres-de-ninguna-manera"
cat >"$TMP/seed3.py" <<'PY3'
import json, sys
path, day = sys.argv[1], sys.argv[2]
with open(path, "a") as f:
    for proj in sys.argv[3:]:
        for i in range(3):
            f.write(json.dumps({"type": "verify_fail", "sig": "red.sh falla", "project": proj, "day": day,
                                "ts": f"{day}T12:0{i}:00Z", "model": "-", "role": "-", "session": f"x{i}",
                                "detail": "red.sh terminó con error"}) + "\n")
PY3
python3 "$TMP/seed3.py" "$EVENTS" "$DAY" demo-a "?" "$LONG"
printf '%s' '{"offsets": {}, "model": {}, "tools": {}, "plan": {}}' >"$BK_LEARN_STATE"
tap_run out 0 python3 "$ROOT/lib/learn.py" --run r-raros
tap_run sigs 0 python3 "$TMP/sigs.py" "$AG/lessons"
[[ "$sigs" == *"-sin-proyecto.md verify_fail::red.sh falla::?"* ]]
tap_check $? "una lección sin proyecto lo dice en el nombre" "archivos: $sigs"
long=0; while read -r f _; do long=$((long + (${#f} > 63))); done <<<"$sigs"
r=0; [ "$long" = 0 ] || r=1; tap_check "$r" "ningún nombre de lección pasa de 60 caracteres" "archivos: $sigs"

tap_done
