#!/usr/bin/env bash
# codex_usage.context_of_codex: el contexto de la sesión de Codex enfocada, leído de sus rollouts locales
# (CODEX_HOME/sessions/**/rollout-*.jsonl). Sin evidencia suficiente da "desconocido", nunca el de otra sesión.
# Con una terminal, el de la sesión que el hook de bk registró para esa terminal (BK_AGENT_STATE_DIR/<sesión>.json).
# Rollouts y estado de prueba en una carpeta temporal: no toca ~/.codex ni ~/.cache.
# shellcheck disable=SC2319  # tap_check recibe $? de la aserción inmediata ([ / [[)
set -u
HERE="$(cd "$(dirname "$0")" && pwd)"; ROOT="$(dirname "$HERE")"
# shellcheck disable=SC1091  # tap.sh se carga al correr
. "$ROOT/scripts/agents/tap.sh"
tap_begin "tests/test_codex_context.sh"
TMP=$(mktemp -d)
# shellcheck disable=SC2016  # se expande al salir, no ahora
tap_at_exit 'rm -rf "$TMP"'
export BK_CONTEXT_FILE="$TMP/context"   # el umbral: sin archivo, el por defecto (200k); nunca el de ~/.config
export CODEX_HOME="$TMP/codex" BK_AGENT_STATE_DIR="$TMP/agents" PYTHONPYCACHEPREFIX="$TMP/pycache"
mkdir -p "$BK_AGENT_STATE_DIR"

# codex ctx <carpeta> [terminal]: llama a codex_usage con el CODEX_HOME y la carpeta de estado de la prueba
codex() { python3 - "$ROOT/lib" "$CODEX_HOME" "$BK_AGENT_STATE_DIR" "$@" <<'PY'
import sys, json; sys.path.insert(0, sys.argv[1]); import codex_usage as C
home, states, cmd, args = sys.argv[2], sys.argv[3], sys.argv[4], sys.argv[5:]
if cmd == "ctx":
    r = C.context_of_codex(args[0], home=home, terminal=args[1] if len(args) > 1 else "", state_dir=states)
    print("none" if r is None else json.dumps(r, sort_keys=True, ensure_ascii=False))
PY
}

# rollout <archivo> <cwd> <input_tokens...>: un rollout con session_meta y un token_count por cada número dado.
# El id de la sesión es el nombre del archivo sin «rollout-» ni «.jsonl» (rollout-b.jsonl es la sesión «b»).
rollout() {
  mkdir -p "$(dirname "$1")"
  python3 - "$1" "$2" "${@:3}" <<'PY'
import sys, json
import os
path, cwd, toks = sys.argv[1], sys.argv[2], sys.argv[3:]
sid = os.path.basename(path)[len("rollout-"):-len(".jsonl")]
out = [json.dumps({"timestamp": "2026-11-28T05:27:15Z", "type": "session_meta",
                   "payload": {"id": sid, "cwd": cwd, "originator": "codex-tui"}})]
for t in toks:
    out.append(json.dumps({"type": "event_msg", "payload": {"type": "token_count", "info": {
        "total_token_usage": {"input_tokens": int(t) * 2},
        "last_token_usage": {"input_tokens": int(t), "cached_input_tokens": 0, "output_tokens": 100},
        "model_context_window": 475000}}}))
open(path, "w").write("\n".join(out) + "\n")
PY
}

# estado <sesión> <terminal> [proveedor]: el registro que deja hooks/codex_handoff.py (el de Claude no trae provider)
estado() {
  if [ $# -gt 2 ]; then prov=",\"provider\": \"$3\""; else prov=""; fi
  printf '{"pane": "%s", "state": "working", "cwd": "%s", "ts": %s%s}\n' "$2" "$TMP/proyecto" "$(date +%s)" "$prov" \
    >"$BK_AGENT_STATE_DIR/$1.json"
}

# mtime: pone la fecha de modificación de un archivo (hace N minutos)
hace() { touch -t "$(date -v-"$2"M +%Y%m%d%H%M.%S)" "$1"; }

S="$CODEX_HOME/sessions/2026/11/28"
rollout "$S/rollout-a.jsonl" "$TMP/proyecto" 27548 150000
hace "$S/rollout-a.jsonl" 30
out=$(codex ctx "$TMP/proyecto")
[ "$out" = '{"level": "warn", "limit": 200000, "tokens": 150000, "unknown": ""}' ]; tap_check $? "toma el input del último token_count de la sesión de la carpeta (sin los de otra) y el umbral configurado" "$out"

rollout "$S/rollout-otra.jsonl" "$TMP/otro" 999999
out=$(codex ctx "$TMP/proyecto")
[ "$out" = '{"level": "warn", "limit": 200000, "tokens": 150000, "unknown": ""}' ]; tap_check $? "no mira las sesiones de otra carpeta, aunque sean más nuevas" "$out"

rollout "$S/rollout-b.jsonl" "$TMP/proyecto" 160000
hace "$S/rollout-b.jsonl" 25
out=$(codex ctx "$TMP/proyecto")
[ "$out" = '{"level": "warn", "limit": 200000, "tokens": 160000, "unknown": ""}' ]; tap_check $? "dos sesiones en la carpeta, ninguna activa hace poco: toma la más nueva" "$out"

out=$(codex ctx "$TMP/proyecto")
[ "$out" = '{"level": "warn", "limit": 200000, "tokens": 160000, "unknown": ""}' ]; tap_check $? "el mismo resultado si se pide otra vez (la cache no devuelve un valor viejo)" "$out"

# El rollout crece: el contexto se actualiza mientras trabaja
rollout "$S/rollout-b.jsonl" "$TMP/proyecto" 160000 170000
out=$(codex ctx "$TMP/proyecto")
[ "$out" = '{"level": "warn", "limit": 200000, "tokens": 170000, "unknown": ""}' ]; tap_check $? "se actualiza cuando el rollout recibe un token_count nuevo" "$out"

# Dos sesiones de la carpeta activas a la vez: no se sabe cuál es la enfocada
rollout "$S/rollout-c.jsonl" "$TMP/proyecto" 5000
hace "$S/rollout-c.jsonl" 2
rollout "$S/rollout-b.jsonl" "$TMP/proyecto" 160000 170000
hace "$S/rollout-b.jsonl" 3
out=$(codex ctx "$TMP/proyecto")
[ "$out" = '{"level": "", "limit": 200000, "tokens": null, "unknown": "hay dos sesiones de Codex activas en esta carpeta"}' ]; tap_check $? "dos sesiones activas en la carpeta: desconocido, no el de una al azar" "$out"

# La terminal enfocada dice cuál: el hook de bk registró la sesión «c» en t7 y la «b» en t3
estado c t7 codex
estado b t3 codex
out=$(codex ctx "$TMP/proyecto" t7)
[ "$out" = '{"level": "", "limit": 200000, "tokens": 5000, "unknown": ""}' ]
tap_check $? "dos sesiones activas en la carpeta: con la terminal t7, el de su sesión (c)" "$out"
out=$(codex ctx "$TMP/proyecto" t3)
[ "$out" = '{"level": "warn", "limit": 200000, "tokens": 170000, "unknown": ""}' ]
tap_check $? "dos sesiones activas en la carpeta: con la terminal t3, el de su sesión (b)" "$out"
rm -f "$S/rollout-c.jsonl" "$BK_AGENT_STATE_DIR/c.json" "$BK_AGENT_STATE_DIR/b.json"
hace "$S/rollout-b.jsonl" 25

# La sesión de la terminal manda aunque otra de la carpeta sea más nueva («a» es de hace 30 min, «b» de hace 25)
estado a t4 codex
out=$(codex ctx "$TMP/proyecto" t4)
[ "$out" = '{"level": "warn", "limit": 200000, "tokens": 150000, "unknown": ""}' ]
tap_check $? "la terminal registró una sesión más vieja que otra de la carpeta: el de la suya, no el de la más nueva" "$out"

# Una terminal sin sesión de Codex registrada: el de la carpeta, como sin terminal
out=$(codex ctx "$TMP/proyecto" t9)
[ "$out" = '{"level": "warn", "limit": 200000, "tokens": 170000, "unknown": ""}' ]
tap_check $? "terminal sin sesión de Codex registrada: el de la carpeta" "$out"

# El registro de una sesión de Claude en esa terminal (sin provider) no cuenta como una de Codex
estado a t6
out=$(codex ctx "$TMP/proyecto" t6)
[ "$out" = '{"level": "warn", "limit": 200000, "tokens": 170000, "unknown": ""}' ]
tap_check $? "un registro sin provider codex en la terminal no elige la sesión: el de la carpeta" "$out"

# La terminal registró una sesión cuyo rollout no está: desconocido, no el de otra sesión de la carpeta
estado zz t5 codex
out=$(codex ctx "$TMP/proyecto" t5)
[ "$out" = '{"level": "", "limit": 200000, "tokens": null, "unknown": "no está el registro de la sesión de Codex de esta terminal"}' ]
tap_check $? "la sesión de la terminal no tiene rollout: desconocido, no el de otra de la carpeta" "$out"

# Dos registros en la misma terminal (el de «b» es viejo y no se borró): el más reciente, «a»
printf '{"pane": "t8", "state": "done", "provider": "codex", "ts": 1}\n' >"$BK_AGENT_STATE_DIR/b.json"
estado a t8 codex
out=$(codex ctx "$TMP/proyecto" t8)
[ "$out" = '{"level": "warn", "limit": 200000, "tokens": 150000, "unknown": ""}' ]
tap_check $? "dos registros en la misma terminal: el de la sesión más reciente" "$out"
rm -f "$BK_AGENT_STATE_DIR"/*.json

# Una sesión sin token_count todavía: desconocido
rollout "$S/rollout-d.jsonl" "$TMP/nuevo"
printf '%s\n' '{"type":"event_msg","payload":{"type":"token_count","info":null}}' >>"$S/rollout-d.jsonl"
out=$(codex ctx "$TMP/nuevo")
[ "$out" = '{"level": "", "limit": 200000, "tokens": null, "unknown": "Codex todavía no informó el uso de contexto"}' ]; tap_check $? "sin token_count con datos: desconocido, no un cero" "$out"

# Ninguna sesión de Codex en la carpeta: desconocido
out=$(codex ctx "$TMP/sin-sesiones")
[ "$out" = '{"level": "", "limit": 200000, "tokens": null, "unknown": "no hay sesión de Codex en esta carpeta"}' ]; tap_check $? "carpeta sin sesiones de Codex: desconocido" "$out"

# Niveles según el umbral: ámbar desde 3/4, rojo desde el umbral (el de bk context)
echo 300k >"$TMP/context"
rollout "$S/rollout-e.jsonl" "$TMP/umbral" 230000
hace "$S/rollout-e.jsonl" 30
out=$(codex ctx "$TMP/umbral")
[ "$out" = '{"level": "warn", "limit": 300000, "tokens": 230000, "unknown": ""}' ]; tap_check $? "con el umbral en 300k, 230k ya es ámbar (3/4)" "$out"
rm -f "$TMP/context"

tap_done
