#!/usr/bin/env bash
# codex_usage.context_of_codex: el contexto de la sesión de Codex enfocada, leído de sus rollouts locales
# (CODEX_HOME/sessions/**/rollout-*.jsonl). Sin evidencia suficiente da "desconocido", nunca el de otra sesión.
# Rollouts de prueba en una carpeta temporal: no toca ~/.codex.
set -u
HERE="$(cd "$(dirname "$0")" && pwd)"; ROOT="$(dirname "$HERE")"
TMP=$(mktemp -d); trap 'rm -rf "$TMP"' EXIT
export BK_CONTEXT_FILE="$TMP/context"   # el umbral: sin archivo, el por defecto (200k); nunca el de ~/.config
export CODEX_HOME="$TMP/codex"
N=0; FAILED=0
check_eq() { N=$((N+1)); if [ "$1" = "$2" ]; then echo "ok $N - $3"; else echo "not ok $N - $3 (got '$1', want '$2')"; FAILED=$((FAILED+1)); fi; }

# codex <comando> ...: llama a codex_usage con el mismo CODEX_HOME de la prueba
codex() { python3 - "$ROOT/lib" "$CODEX_HOME" "$@" <<'PY'
import sys, json; sys.path.insert(0, sys.argv[1]); import codex_usage as C
home, cmd, args = sys.argv[2], sys.argv[3], sys.argv[4:]
if cmd == "ctx":
    r = C.context_of_codex(args[0], home=home)
    print("none" if r is None else json.dumps(r, sort_keys=True, ensure_ascii=False))
PY
}

# rollout <archivo> <cwd> <input_tokens...>: un rollout con session_meta y un token_count por cada número dado
rollout() {
  mkdir -p "$(dirname "$1")"
  python3 - "$1" "$2" "${@:3}" <<'PY'
import sys, json
path, cwd, toks = sys.argv[1], sys.argv[2], sys.argv[3:]
out = [json.dumps({"timestamp": "2026-11-28T05:27:15Z", "type": "session_meta",
                   "payload": {"id": "s", "cwd": cwd, "originator": "codex-tui"}})]
for t in toks:
    out.append(json.dumps({"type": "event_msg", "payload": {"type": "token_count", "info": {
        "total_token_usage": {"input_tokens": int(t) * 2},
        "last_token_usage": {"input_tokens": int(t), "cached_input_tokens": 0, "output_tokens": 100},
        "model_context_window": 475000}}}))
open(path, "w").write("\n".join(out) + "\n")
PY
}

# mtime: pone la fecha de modificación de un archivo (hace N minutos)
hace() { touch -t "$(date -v-"$2"M +%Y%m%d%H%M.%S)" "$1"; }

S="$CODEX_HOME/sessions/2026/11/28"
rollout "$S/rollout-a.jsonl" "$TMP/proyecto" 27548 150000
hace "$S/rollout-a.jsonl" 30
check_eq "$(codex ctx "$TMP/proyecto")" '{"level": "warn", "limit": 200000, "tokens": 150000, "unknown": ""}' \
  "toma el input del último token_count de la sesión de la carpeta (sin los de otra) y el umbral configurado"

rollout "$S/rollout-otra.jsonl" "$TMP/otro" 999999
check_eq "$(codex ctx "$TMP/proyecto")" '{"level": "warn", "limit": 200000, "tokens": 150000, "unknown": ""}' \
  "no mira las sesiones de otra carpeta, aunque sean más nuevas"

rollout "$S/rollout-b.jsonl" "$TMP/proyecto" 160000
hace "$S/rollout-b.jsonl" 25
check_eq "$(codex ctx "$TMP/proyecto")" '{"level": "warn", "limit": 200000, "tokens": 160000, "unknown": ""}' \
  "dos sesiones en la carpeta, ninguna activa hace poco: toma la más nueva"

check_eq "$(codex ctx "$TMP/proyecto")" '{"level": "warn", "limit": 200000, "tokens": 160000, "unknown": ""}' \
  "el mismo resultado si se pide otra vez (la cache no devuelve un valor viejo)"

# El rollout crece: el contexto se actualiza mientras trabaja
rollout "$S/rollout-b.jsonl" "$TMP/proyecto" 160000 170000
check_eq "$(codex ctx "$TMP/proyecto")" '{"level": "warn", "limit": 200000, "tokens": 170000, "unknown": ""}' \
  "se actualiza cuando el rollout recibe un token_count nuevo"

# Dos sesiones de la carpeta activas a la vez: no se sabe cuál es la enfocada
rollout "$S/rollout-c.jsonl" "$TMP/proyecto" 5000
hace "$S/rollout-c.jsonl" 2
rollout "$S/rollout-b.jsonl" "$TMP/proyecto" 160000 170000
hace "$S/rollout-b.jsonl" 3
check_eq "$(codex ctx "$TMP/proyecto")" '{"level": "", "limit": 200000, "tokens": null, "unknown": "hay dos sesiones de Codex activas en esta carpeta"}' \
  "dos sesiones activas en la carpeta: desconocido, no el de una al azar"
rm -f "$S/rollout-c.jsonl"
hace "$S/rollout-b.jsonl" 25

# Una sesión sin token_count todavía: desconocido
rollout "$S/rollout-d.jsonl" "$TMP/nuevo"
printf '%s\n' '{"type":"event_msg","payload":{"type":"token_count","info":null}}' >>"$S/rollout-d.jsonl"
check_eq "$(codex ctx "$TMP/nuevo")" '{"level": "", "limit": 200000, "tokens": null, "unknown": "Codex todavía no informó el uso de contexto"}' \
  "sin token_count con datos: desconocido, no un cero"

# Ninguna sesión de Codex en la carpeta: desconocido
check_eq "$(codex ctx "$TMP/sin-sesiones")" '{"level": "", "limit": 200000, "tokens": null, "unknown": "no hay sesión de Codex en esta carpeta"}' \
  "carpeta sin sesiones de Codex: desconocido"

# Niveles según el umbral: ámbar desde 3/4, rojo desde el umbral (el de bk context)
echo 300k >"$TMP/context"
rollout "$S/rollout-e.jsonl" "$TMP/umbral" 230000
hace "$S/rollout-e.jsonl" 30
check_eq "$(codex ctx "$TMP/umbral")" '{"level": "warn", "limit": 300000, "tokens": 230000, "unknown": ""}' \
  "con el umbral en 300k, 230k ya es ámbar (3/4)"
rm -f "$TMP/context"

[ "$FAILED" -eq 0 ] || { echo "# $FAILED de $N fallaron"; exit 1; }
echo "1..$N"
