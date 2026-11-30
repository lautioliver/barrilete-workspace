#!/usr/bin/env bash
# Cómo se ven las lecciones para una persona (bk lessons y bk lessons show): de qué tipo, dónde, cuántas veces,
# qué pasó y qué regla se propone, sin frontmatter ni comentarios ni links de Obsidian. Vault de prueba.
set -u
HERE="$(cd "$(dirname "$0")" && pwd)"; ROOT="$(dirname "$HERE")"
TMP=$(cd "$(mktemp -d)" && pwd -P)
cleanup() { rm -rf "$TMP"; }
# shellcheck disable=SC1091  # tap.sh se carga en tiempo de ejecución
. "$ROOT/scripts/agents/tap.sh"
tap_begin "tests/test_lessons_view.sh"
tap_at_exit cleanup
export HOME="$TMP/home"; mkdir -p "$HOME"
export BARRILETE_VAULT="$TMP/vault"; AG="$BARRILETE_VAULT/agents"; mkdir -p "$AG/lessons"
export BK_LEARN_DIR="$TMP/learn" NO_COLOR=1 COLUMNS=80
unset BK_TASK_DIR BK_HUMAN
has() { local r=0; case "$1" in *"$2"*) ;; *) r=1 ;; esac; tap_check "$r" "$3" "no está «$2» en «$1»"; }
hasnt() { local r=0; case "$1" in *"$2"*) r=1 ;; esac; tap_check "$r" "$3" "está «$2» en «$1»"; }
lessons_py() { python3 "$ROOT/lib/lessons.py" "$@" 2>&1; }
LARGO="$(printf 'palabra%.0s ' $(seq 1 40))"
cat >"$AG/lessons/baranda-mergear-un-pr.md" <<'L'
---
status: proposed   # proposed → accepted (entra a INDEX.md) | retired
type: guardrail_block
signature: "guardrail_block::mergear un PR::abra"
scope: abra      # global, o el proyecto donde aplica
count: 7
first_seen: 2026-11-15
last_seen: 2026-11-21
---
# Baranda: mergear un PR

Patrón detectado por `bk learn`: 7 veces en 14 días.

## Ejemplos
- 2026-11-15 · abra · opus-5-5: mergear un PR
- 2026-11-21 · abra · opus-5-5: mergear un PR

## Regla para los agentes
<!-- Una línea. Es lo único que pasa a INDEX.md cuando status: accepted. Vacía = no entra. -->
No intentes mergear un PR: es una acción humana.

## Notas
<!-- Si la regla es de un solo proyecto, considerá llevarla a su AGENTS.md. -->

<!-- bk:links -->
## Relacionado
- [[INDEX]] · [[patterns]] · [[mapa]]
<!-- /bk:links -->
L
cat >"$AG/lessons/trabado-abra-37.md" <<L
---
status: proposed
type: stale_grave
scope: abra-37
count: 3
first_seen: 2026-11-20
last_seen: 2026-11-20
---
# Trabado: ¿trabado?

## Ejemplos
- 2026-11-20 · abra-37 · opus-5-5: $LARGO

## Regla para los agentes
<!-- vacía -->

L
cat >"$AG/lessons/vieja.md" <<'L'
---
status: accepted
type: loop
scope: global
count: 5
---
# Loop: x

## Regla para los agentes
Una regla ya aceptada.
L

out=$(lessons_py)
has "$out" "Lecciones por revisar: 2" "el listado cuenta solo las que esperan"
has "$out" "Baranda · abra · 7 veces · del 2026-11-15 al 2026-11-21" "cada lección dice tipo, proyecto, veces y fechas"
has "$out" "Intentó:" "dice que fue lo que intentó el agente (no solo «Pasó»)"
has "$out" "Regla:      No intentes mergear un PR" "muestra la regla propuesta"
has "$out" "(sin regla: para aceptarla hay que escribirla con --rule)" "avisa cuando falta la regla"
has "$out" "bk lessons show baranda-mergear-un-pr" "cada tarjeta trae el comando con el nombre entero"
hasnt "$out" "vieja" "el listado no muestra las aceptadas"
hasnt "$out" "signature" "el listado no vuelca el frontmatter"
anchos=$(printf '%s\n' "$out" | awk '{ if (length($0) > m) m = length($0) } END { print m }')
r=0; [ "$anchos" -le 100 ] || r=1; tap_check "$r" "el listado entra en el ancho de la pantalla" "línea de $anchos caracteres"
r=0; printf '%s\n' "$out" | grep -E 'Trabado:' | awk '{ if (length($0) > 80) exit 1 }' || r=1
tap_check "$r" "un texto largo se ajusta a las 80 columnas de la pantalla" "la línea de «Trabado:» pasa de 80"
tarjeta=$(printf '%s\n' "$out" | awk '/Trabado:/{on=1} /Regla:/{on=0} on')   # solo las líneas de «Trabado:»
n=$(printf '%s\n' "$tarjeta" | wc -l | tr -d ' ')
r=0; [ "$n" -eq 3 ] || r=1; tap_check "$r" "un texto muy largo se corta en 3 líneas" "son $n líneas"
r=0; case "$tarjeta" in *"…") ;; *) r=1 ;; esac; tap_check "$r" "y la última termina en puntos suspensivos" "termina en «${tarjeta##*$'\n'}»"

out=$(lessons_py show baranda-mergear-un-pr)
has "$out" "Baranda · abra" "show abre con el tipo y el proyecto"
has "$out" "Se vio 7 veces (del 2026-11-15 al 2026-11-21) · estado: por revisar" "show dice cuántas veces y el estado"
has "$out" "Qué pasó" "show tiene la sección «Qué pasó»"
has "$out" "  • mergear un PR" "show lista el ejemplo una sola vez"
n=$(printf '%s\n' "$out" | grep -c "mergear un PR$")
r=0; [ "$n" -eq 1 ] || r=1; tap_check "$r" "show no repite los ejemplos iguales" "aparece $n veces"
has "$out" "bk lessons accept baranda-mergear-un-pr" "show dice cómo aceptarla"
hasnt "$out" "<!--" "show no muestra los comentarios del archivo"
hasnt "$out" "[[INDEX]]" "show no muestra los links de Obsidian"
hasnt "$out" "status:" "show no muestra el frontmatter"
has "$(lessons_py show trabado-abra-37)" 'accept trabado-abra-37 --rule "<una línea>"' "show de una lección sin regla pide --rule"
has "$(lessons_py show vieja)" "estado: aceptada" "show de una aceptada dice su estado"
hasnt "$(lessons_py show vieja)" "bk lessons accept" "show de una aceptada no ofrece aceptarla"
has "$(lessons_py show baranda-mergear-un-pr --raw)" "status: proposed" "--raw muestra el archivo entero"
has "$(lessons_py show baranda-mergear-un-pr --raw)" "[[INDEX]]" "--raw no lo edita"
tap_done
