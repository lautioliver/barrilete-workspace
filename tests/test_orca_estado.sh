#!/usr/bin/env bash
# shellcheck disable=SC2319,SC2164,SC2016  # tap_at_exit expande al salir; "<condición>; tap_check $?" es el patrón de los tests (tap.sh)
# El estado de los agentes de Orca (#154): el hook anota el handle como pane, lib/agents.py y bk ls lo muestran, y
# context_hook.py reconoce el backend. Aislado como tests/test_orca.sh: HOME y estado en una carpeta temporal, el `orca`
# falso (tests/orca_fake.py) y tmux y gh que fallan y anotan.
set -u
HERE="$(cd "$(dirname "$0")" && pwd)"; ROOT="$(dirname "$HERE")"
# shellcheck disable=SC1091  # tap.sh se carga en tiempo de ejecución
. "$ROOT/scripts/agents/tap.sh"
tap_begin "tests/test_orca_estado.sh"
TMP=$(cd "$(mktemp -d /tmp/bkoe.XXXXXX)" && pwd -P)
tap_at_exit 'rm -rf "$TMP" 2>/dev/null || { sleep 2; rm -rf "$TMP"; }'
unset TMUX TMUX_PANE HC_TERMINAL_ID ORCA_TERMINAL_HANDLE BK_ACCOUNT BK_ACCOUNT_CLAUDE BK_TASK_DIR BK_PROJECT BK_TMP_ROOT TMPDIR GH_CONFIG_DIR
export BK_BACKEND=orca HOME="$TMP/h" XDG_STATE_HOME="$TMP/state" BK_FORCE=1 BK_BOT=0 BK_NO_WARM=1 OR_FAKE="$TMP/orca" \
       PYTHONPYCACHEPREFIX="$TMP/pycache" BK_TEST_STRICT=1 BK_REMOTE=0
STATE="$HOME/.cache/sketchybar/agents"
REG="$HOME/.cache/bk/orca/terminals.json"
mkdir -p "$HOME" "$TMP/fake" "$OR_FAKE" "$STATE" "${REG%/*}" "$TMP/wt"
printf '#!/bin/sh\nexec python3 "%s/orca_fake.py" "$@"\n' "$HERE" >"$TMP/fake/orca"
for b in tmux gh; do printf '#!/bin/sh\necho "%s $*" >> "%s/otros.log"\nexit 4\n' "$b" "$TMP" >"$TMP/fake/$b"; done
chmod +x "$TMP/fake"/*; : >"$TMP/otros.log"; : >"$OR_FAKE/log"
out=""
W="$TMP/wt"
reg() { # <handle> <ventana> <ref>
  jq --arg h "$1" --arg w "$2" --arg r "$3" --arg d "$W" '.[$h] = {kind: "agent", win: $w, project: "proj", role: "implementer", ref: $r, account: "", dir: $d, wt: $d, ts: 1}' "$REG" >"$REG.n" && mv "$REG.n" "$REG"
}
echo '{}' >"$REG"
reg term_1 i7 '#7'; reg term_2 i8 '#8'
printf '{"n": 2, "terminals": [{"handle": "term_1", "title": "i7", "worktreePath": "%s", "command": ""}, {"handle": "term_2", "title": "i8", "worktreePath": "%s", "command": ""}]}' "$W" "$W" >"$OR_FAKE/state.json"
# hook.sh <handle> <evento> [extra del JSON]: el hook de estado con el evento por stdin, como lo corre Claude Code
cat >"$TMP/hook.sh" <<EOS
#!/bin/bash
printf '{"session_id":"sess-%s","hook_event_name":"%s","cwd":"%s"%s}' "\$1" "\$2" "$W" "\${3:-}" \\
  | ORCA_TERMINAL_HANDLE="\$1" PATH="$TMP/fake:\$PATH" "$ROOT/hooks/agent_state.sh"
EOS
chmod +x "$TMP/hook.sh"

# --- el hook ---
tap_run out 0 "$TMP/hook.sh" term_1 UserPromptSubmit
p=$(jq -r '.pane' "$STATE/sess-term_1.json")
[ "$p" = term_1 ]; tap_check $? "hook: anota el pane de la sesión de Orca con su handle" "$p"
s=$(jq -r '.state' "$STATE/sess-term_1.json")
[ "$s" = working ]; tap_check $? "hook: UserPromptSubmit deja el estado working" "$s"
tap_run out 0 "$TMP/hook.sh" term_2 PermissionRequest ',"tool_name":"Bash"'
s=$(jq -r '"\(.state) \(.wait)"' "$STATE/sess-term_2.json")
[ "$s" = "waiting permission" ]; tap_check $? "hook: PermissionRequest deja waiting y permission" "$s"

# --- lib/agents.py ---
tap_run out 0 env PATH="$TMP/fake:$PATH" python3 "$ROOT/lib/agents.py" state term_1
[ "$out" = working ]; tap_check $? "agents.py state: el estado de una terminal de Orca" "$out"
tap_run out 0 env PATH="$TMP/fake:$PATH" python3 "$ROOT/lib/agents.py" waiting --json
w=$(jq -r '.[0].win // empty' <<<"$out" 2>/dev/null)
[ "$w" = i8 ]; tap_check $? "agents.py waiting: lista al agente de Orca que pide permiso" "$out"
tap_run out 0 env PATH="$TMP/fake:$PATH" python3 "$ROOT/lib/agents.py" list
[[ "$out" == *i7* && "$out" == *i8* ]]; tap_check $? "agents.py list: lista los agentes de Orca del registro" "$out"
tap_run out 0 env PATH="$TMP/fake:$PATH" python3 "$ROOT/lib/agents.py" resolve i7
[ "$out" = i7 ]; tap_check $? "agents.py resolve: encuentra al agente de Orca por su ventana" "$out"
printf 'Do you want to proceed?\n' >"$OR_FAKE/screen-term_2"
tap_run out 0 env PATH="$TMP/fake:$PATH" python3 "$ROOT/lib/agents.py" waiting --json
q=$(jq -r '.[0].question // empty' <<<"$out" 2>/dev/null)
[ -n "$q" ]; tap_check $? "agents.py: lee la pantalla del agente con orca terminal read" "$out"
n=$(awk 'END {print NR}' "$TMP/otros.log")
[ "$n" = 0 ]; tap_check $? "agents.py: con Orca no llama a tmux ni a gh" "$(cat "$TMP/otros.log")"
echo siempre >"$OR_FAKE/list-falla"
tap_run out 0 env PATH="$TMP/fake:$PATH" python3 "$ROOT/lib/agents.py" list
[[ "$out" != *i7* ]]; tap_check $? "agents.py: si Orca no responde no inventa agentes" "$out"
rm -f "$OR_FAKE/list-falla"

# una consulta de agents.py le pide la lista de terminales a Orca una sola vez (con Orca lento, no se suma una espera por llamada)
: >"$OR_FAKE/log"
tap_run out 0 env PATH="$TMP/fake:$PATH" python3 "$ROOT/lib/agents.py" waiting --json
n=$(awk 'index($0, "terminal list") == 1 {c++} END {print c + 0}' "$OR_FAKE/log")
[ "$n" = 1 ]; tap_check $? "agents.py: pide terminal list una sola vez por consulta" "$n llamadas: $(cat "$OR_FAKE/log")"

# bk monitor corre gather() en cada refresco, en el mismo proceso: la lista de terminales de Orca se vuelve a pedir en cada uno
cat >"$TMP/gather2.py" <<EOP
import sys, json, os
sys.path.insert(0, "$ROOT/lib")
import agents as AG
def wins(): return sorted(a["win"] for a in AG.gather(fetch_titles=False, look=False))
fake = os.environ["OR_FAKE"] + "/state.json"
st = json.load(open(fake))
before = wins()
st["terminals"] = [t for t in st["terminals"] if t["handle"] != "term_1"]
json.dump(st, open(fake, "w"))
after = wins()
open(os.environ["OR_FAKE"] + "/list-falla", "w").write("una-vez")
fallo = wins()
vuelve = wins()
print(json.dumps([before, after, fallo, vuelve]))
EOP
cp "$OR_FAKE/state.json" "$TMP/state.orig"
tap_run out 0 env PATH="$TMP/fake:$PATH" python3 "$TMP/gather2.py"
[ "$out" = '[["i7", "i8"], ["i8"], [], ["i8"]]' ]; tap_check $? "gather: cada refresco vuelve a pedir las terminales a Orca (se va una, falla una, se recupera)" "$out"
cp "$TMP/state.orig" "$OR_FAKE/state.json"; rm -f "$OR_FAKE/list-falla"

# una fila cortada al ancho de la terminal (tailRows.wrapped) se une con la siguiente, como tmux con -J
cat >"$TMP/text.py" <<EOP
import sys
sys.path.insert(0, "$ROOT/lib")
import agents as A
try:
    print(repr(A.pane_text("term_2")))
except Exception as e:   # un tail raro no tiene que tumbar la lectura
    print("crash", type(e).__name__)
EOP
printf '¿Querés que siga con \n~~el PR?\n' >"$OR_FAKE/screen-term_2"
tap_run out 0 env PATH="$TMP/fake:$PATH" python3 "$ROOT/lib/agents.py" waiting --json
q=$(jq -r '.[0].question // empty' <<<"$out" 2>/dev/null)
[ "$q" = "¿Querés que siga con el PR?" ]; tap_check $? "agents.py: une las filas cortadas al ancho de la terminal" "got '$q'"
printf 'Do you want \n~~to proceed?\n' >"$OR_FAKE/screen-term_2"
tap_run out 0 env PATH="$TMP/fake:$PATH" python3 "$TMP/text.py"
[ "$out" = "'Do you want to proceed?'" ]; tap_check $? "pane_text: una pregunta de permiso partida en dos filas sale en una" "got $out"

# un tail que no es una lista de líneas (null, un número) no tumba la lectura
echo null >"$OR_FAKE/rawtail-term_2"
tap_run out 0 env PATH="$TMP/fake:$PATH" python3 "$TMP/text.py"
[ "$out" = "''" ]; tap_check $? "pane_text: un tail null se toma como vacío" "got $out"
echo 5 >"$OR_FAKE/rawtail-term_2"
tap_run out 0 env PATH="$TMP/fake:$PATH" python3 "$TMP/text.py"
[ "$out" = "''" ]; tap_check $? "pane_text: un tail numérico se toma como vacío" "got $out"
echo '{"a": 1}' >"$OR_FAKE/rawtail-term_2"
tap_run out 0 env PATH="$TMP/fake:$PATH" python3 "$TMP/text.py"
[ "$out" = "''" ]; tap_check $? "pane_text: un tail que es un objeto se toma como vacío" "got $out"
rm -f "$OR_FAKE/rawtail-term_2"

# --- bk ls ---
tap_run out 0 env PATH="$TMP/fake:$PATH" "$ROOT/bin/bk" ls
l7=$(awk '/i7/' <<<"$out"); l8=$(awk '/i8/' <<<"$out")
[[ "$l7" == *working* ]]; tap_check $? "ls: muestra working al agente que trabaja" "$out"
[[ "$l8" == *waiting* ]]; tap_check $? "ls: muestra waiting al agente que pide permiso" "$out"
tap_run out 0 "$TMP/hook.sh" term_1 Stop
tap_run out 0 env PATH="$TMP/fake:$PATH" "$ROOT/bin/bk" ls
l7=$(awk '/i7/' <<<"$out")
[[ "$l7" == *done* ]]; tap_check $? "ls: muestra done al agente que terminó" "$out"

# --- context_hook.py ---
tap_run out 0 env BK_BACKEND=orca python3 -c "import sys; sys.path.insert(0, '$ROOT/lib'); import context_hook as c; print(c.next_chat())"
[[ "$out" == *"bk handoff"* && "$out" != *alt+* ]]; tap_check $? "context_hook: con Orca manda a bk handoff, no a las teclas de tmux ni de Herdr" "$out"

tap_done
