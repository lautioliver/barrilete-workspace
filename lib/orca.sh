# shellcheck shell=bash
# shellcheck disable=SC2016  # los filtros de jq van entre comillas simples: sus $h, $k… son de jq, no de bash
# Los chats y los agentes de bk en la app Orca (lo carga bin/bk).
# Cada agente es una terminal de Orca en el workspace de su worktree (<repo>-wt/N), vinculado a su issue y colgado
# del workspace principal; así se ve en la barra de Orca y el panel Épicas lo reconoce. Todo pasa por la CLI de Orca
# (`orca terminal create|list|read|send|close|focus`, `orca worktree set|activate`), con --json.
# Orca no deja etiquetar terminales: lo que bk sabe de cada una vive en un registro propio,
# ~/.cache/bk/orca/terminals.json: {"<handle>": {kind, win, project, role, ref, account, dir, ts}}. El "pane" de bk
# es el handle de la terminal (term_…), el mismo que Orca pone en ORCA_TERMINAL_HANDLE.
# Si Orca no responde, las consultas lo dicen y fallan: no es lo mismo que no tener agentes.
OR_BIN="${BK_ORCA:-orca}"
OR_REG="${BK_ORCA_REG:-$HOME/.cache/bk/orca/terminals.json}"

or_cli() { "$OR_BIN" "$@"; }

need_orca() {
  command -v "$OR_BIN" >/dev/null || die "falta orca, la CLI de Orca (abrí Orca)"
}

# or_live: las terminales vivas de Orca, {handle: carpeta de su workspace} (un objeto de JSON). Falla, sin imprimir nada,
# si Orca no responde. Una terminal huérfana (Orca se reinició) viene con worktreePath vacío: su carpeta sale de
# worktreeId ("<repo>::<carpeta>").
or_live() {
  local j
  j=$(or_cli terminal list --json 2>/dev/null) || return 1
  jq -ce 'if .ok == true and (.result.terminals | type) == "array" then .result.terminals else error("sin lista") end
          | [.[] | {(.handle): (if (.worktreePath // "") != "" then .worktreePath
                                else ((.worktreeId // "") | if contains("::") then split("::") | last else "" end) end)}]
          | add // {}' <<<"$j" 2>/dev/null
}
or_mute() { printf 'bk: Orca no responde (orca terminal list): no sé qué agentes siguen vivos\n' >&2; }

# or_reg_edit <filtro de jq> [--arg …]: cambia el registro con candado (dos bk que lanzan a la vez no se pisan)
or_reg_edit() {
  local filter="$1" lock="$OR_REG.lock" tmp got=0 m; shift
  mkdir -p "${OR_REG%/*}"
  for _ in $(seq 50); do
    if mkdir "$lock" 2>/dev/null; then got=1; break; fi
    # un candado de más de 10 s es de un proceso que murió: se saca y se vuelve a probar
    m=$(stat -f %m "$lock" 2>/dev/null || stat -c %Y "$lock" 2>/dev/null || echo "")
    if [ -n "$m" ] && [ $(( $(date +%s) - m )) -gt 10 ]; then rmdir "$lock" 2>/dev/null; continue; fi
    sleep 0.1
  done
  # sin el candado no se escribe, y el de otro bk nunca se borra
  [ "$got" = 1 ] || { printf 'bk: el registro de Orca lo está usando otro bk (%s)\n' "$lock" >&2; return 1; }
  [ -s "$OR_REG" ] || echo '{}' >"$OR_REG"
  tmp="$OR_REG.$$"
  if jq "$@" "$filter" "$OR_REG" >"$tmp" 2>/dev/null; then mv "$tmp" "$OR_REG"; else rm -f "$tmp"; rmdir "$lock" 2>/dev/null; return 1; fi
  rmdir "$lock" 2>/dev/null
  return 0
}

# or_reg_add <handle> <kind> <ventana> <proyecto> <rol> <ref> <cuenta> <carpeta> <worktree de Orca>: lo anota y, de paso,
# saca las terminales que Orca ya cerró (si Orca no responde no saca ninguna: no se sabe cuáles viven). wt es la carpeta
# del workspace donde Orca la abrió, como la escribe Orca: con ella se sabe que un handle sigue siendo de esta terminal.
or_reg_add() {
  local live; live=$(or_live) || live=null
  or_reg_edit '(if $live == null then . else with_entries(select(.key as $x | $live | has($x))) end)
               | (($live // {})[$h] // "") as $seen
               | .[$h] = {kind: $k, win: $w, project: $p, role: $r, ref: $ref, account: $a, dir: $d,
                          wt: (if $seen != "" then $seen else $wt end), ts: (now | floor)}' \
    --argjson live "$live" --arg h "$1" --arg k "$2" --arg w "$3" --arg p "$4" --arg r "$5" --arg ref "$6" --arg a "$7" \
    --arg d "$8" --arg wt "$9"
}
or_reg_del() { or_reg_edit 'del(.[$h])' --arg h "$1"; }

# or_reg <handle> <campo>: su valor en el registro (vacío si no está)
or_reg() { jq -r --arg h "$1" --arg f "$2" '.[$h][$f] // empty' "$OR_REG" 2>/dev/null || true; }

# or_terms <tipo>: "ventana<TAB>handle<TAB>proyecto<TAB>rol<TAB>ref" de cada terminal del registro de ese tipo (agent o
# chat) que sigue viva en Orca, en el mismo workspace donde se abrió (un handle que ahora es de otra terminal no
# cuenta). Falla y avisa si Orca no responde.
or_terms() {
  local live
  [ -s "$OR_REG" ] || return 0
  live=$(or_live) || { or_mute; return 1; }
  jq -r --argjson live "$live" --arg k "$1" \
    'to_entries[] | select(.value.kind == $k and (.key as $h | $live | has($h))
                           and ((.value.wt // "") == "" or $live[.key] == "" or $live[.key] == .value.wt))
     | [.value.win, .key, .value.project, .value.role, .value.ref] | @tsv' "$OR_REG" 2>/dev/null || true
}
# or_agents: los agentes (kind agent) vivos
or_agents() { or_terms agent; }

# or_term_of_win <ventana>: el handle del agente vivo con esa ventana (vacío si no hay)
or_term_of_win() { or_agents | awk -F'\t' -v w="$1" '$1 == w {print $2; exit}'; }

# or_resolve <algo>: la ventana de un agente por su nombre exacto o, si es la única, por una parte del nombre.
# Si no hay o hay varias, lo dice y falla.
or_resolve() {
  local q="$1" wins hits n
  wins=$(or_agents | cut -f1) || return 1
  if grep -qxF -- "$q" <<<"$wins"; then printf '%s' "$q"; return 0; fi
  hits=$(grep -iF -- "$q" <<<"$wins" || true)
  n=$(grep -c . <<<"$hits" || true)
  [ "$n" = 1 ] && { printf '%s' "$hits"; return 0; }
  if [ "$n" = 0 ]; then printf 'bk: ningún agente de Orca se llama %s (bk ls)\n' "$q" >&2
  else printf 'bk: %s puede ser cualquiera de estos: %s\n' "$q" "$(tr '\n' ' ' <<<"$hits")" >&2; fi
  return 1
}

# or_fallback_wt: la carpeta de algún workspace que Orca conoce (el primero de su lista), para los chats que no son de ningún
# proyecto (un chat suelto desde el home) cuando el ancla tampoco lo es. Vacío si Orca no lo dice.
or_fallback_wt() { or_cli worktree list --json 2>/dev/null | jq -r '.result.worktrees[0].path // empty' 2>/dev/null || true; }

# or_launch <ventana> <carpeta> <comando de shell> [-e VAR=valor …]: el agente (o el chat) en una terminal nueva de Orca, en el
# workspace de su carpeta (si Orca no lo conoce, en el del proyecto, con cd; y si tampoco, en cualquiera que Orca conozca).
# Imprime "handle<TAB>worktree de Orca".
# La shell de la terminal queda abierta cuando el agente termina, para leer lo último, y --keep-open la deja viva
# aunque se cierre la terminal de quien lanzó (un agente de Orca que corre bk run).
or_launch() {
  local win="$1" dir="$2" full="$3" kv envv=() cmd out h="" wt tries; shift 3
  for kv in "$@"; do [ "$kv" = -e ] || envv+=("$(sq "$kv")"); done
  cmd="cd $(sq "$dir") && env ${envv[*]+"${envv[*]}"} bash -c $(sq "$full")"
  # OR_ANCHOR: el workspace de respaldo, si la carpeta no es de ningún workspace (chat suelto)
  if [ -n "${OR_ANCHOR:-}" ]; then tries=("$OR_ANCHOR")
  else tries=("$dir"); [ "$(project_top "$dir")" = "$dir" ] || tries+=("$(project_top "$dir")"); fi
  for wt in "${tries[@]}"; do
    out=$(or_cli terminal create --worktree "path:$wt" --title "${OR_TITLE:-$win}" --command "$cmd" --keep-open --json 2>/dev/null) || out=""
    h=$(jq -r '.result.terminal.handle // empty' <<<"$out" 2>/dev/null)
    [ -z "$h" ] || break
  done
  # el respaldo de cualquier workspace es solo de los chats (or_chat pone OR_CHAT): un agente de bk run falla con el error de Orca
  if [ -z "$h" ] && [ -n "${OR_CHAT:-}" ]; then
    wt=$(or_fallback_wt)
    for kv in "${tries[@]}"; do [ "$kv" != "$wt" ] || wt=""; done   # ya probada: no se reintenta
    if [ -n "$wt" ]; then
      out=$(or_cli terminal create --worktree "path:$wt" --title "${OR_TITLE:-$win}" --command "$cmd" --keep-open --json 2>/dev/null) || out=""
      h=$(jq -r '.result.terminal.handle // empty' <<<"$out" 2>/dev/null)
    fi
  fi
  [ -n "$h" ] || { printf 'bk: Orca no creó la terminal de %s: %s\n' "$win" "$(jq -r '.error.message // empty' <<<"$out" 2>/dev/null)" >&2; return 1; }
  printf '%s\t%s' "$h" "$wt"
}

# or_link <carpeta> [issue]: el workspace del worktree del agente, colgado del principal y, si viene un issue (el número
# de un issue de verdad, no el de un PR), vinculado a él. Solo si es un worktree aparte; no corta nada si Orca no lo conoce.
or_link() {
  local dir="$1" n="${2:-}" top
  top=$(project_top "$dir")
  [ "$top" != "$dir" ] || return 0
  local args=(worktree set --worktree "path:$dir")
  [[ "$n" =~ ^[0-9]+$ ]] && args+=(--issue "$n")
  args+=(--parent-worktree "path:$top" --json)
  or_cli "${args[@]}" >/dev/null 2>&1 || info "(Orca no vinculó el workspace de $dir a su issue)"
  # La preferencia es de la persona: bk avisa, no la cambia
  if [ "$(or_cli repo show --repo "path:$top" --json 2>/dev/null | jq -r '.result.repo.externalWorktreeVisibility // empty' 2>/dev/null)" = hide ]; then
    info "(Orca oculta los worktrees que no creó: no vas a ver este en la barra ni en el panel Épicas. Se muestran con esto:)"
    info "  orca repo set --repo $(sq "path:$top") --external-worktree-visibility show"
  fi
}

# or_go <handle>: mostrar esa terminal en Orca
or_go() { or_cli terminal focus --terminal "$1" --json >/dev/null 2>&1 || die "Orca no mostró la terminal $1"; }

# or_stop <ventana>: cierra su terminal, cancela su tarea y limpia su estado. Solo terminales del registro de bk.
or_stop() {
  local win="$1" h td f
  h=$(or_term_of_win "$win"); [ -n "$h" ] || die "no encuentro a $win entre los agentes de bk en Orca (bk ls)"
  td=$(python3 "$TASKS" find --window "$win" 2>/dev/null || true)
  [ -z "$td" ] || python3 "$TASKS" cancel "$td" >/dev/null
  or_cli terminal close --terminal "$h" --json >/dev/null 2>&1 || die "Orca no cerró $win ($h)"
  or_reg_del "$h" || true
  for f in "$STATE_DIR"/*.json; do
    [ -f "$f" ] && [ "$(jq -r '.pane // ""' "$f" 2>/dev/null)" = "$h" ] && rm -f "$f"
  done
  info "cerrada $win (el worktree, si había, queda: cleanup.sh lo limpia cuando el issue cierre)"
}

# or_ls: los agentes de bk en Orca (los del registro que siguen vivos), con su estado según el hook (pane_state de bin/bk:
# working, waiting, done…; "-" si todavía no hay sesión)
or_ls() {
  local rows line h st out=""; rows=$(or_agents 2>/dev/null) || { or_mute; return 0; }
  [ -n "$rows" ] || { echo "sin agentes en Orca"; return 0; }
  while IFS= read -r line; do
    h=$(cut -f2 <<<"$line"); st=$(pane_state "$h"); [ -n "$st" ] || st=-
    out+="$(awk -F'\t' -v OFS='\t' -v s="$st" '{for (i = 1; i <= 5; i++) if ($i == "") $i = "-"; print $0, s}' <<<"$line")"$'\n'
  done <<<"$rows"
  { printf 'VENTANA\tTERMINAL\tPROYECTO\tROL\tREF\tESTADO\n'; printf '%s' "$out"; } | column -t -s $'\t'
}

# or_open [proyecto|ruta]: el workspace de ese proyecto en Orca. Sin argumento: los workspaces de Orca.
or_open() {
  local q="${1:-}" dir
  need_orca
  if [ -z "$q" ]; then
    or_cli worktree list --json 2>/dev/null | jq -r '.result.worktrees[]? | "  \(.displayName // "-")\t\(.path)"' | column -t -s $'\t'
    echo; info "bk open <proyecto|ruta> muestra el workspace de ese proyecto en Orca"
    return
  fi
  dir=$(resolve_project "$q") || dir=""
  [ -n "$dir" ] || die "no encuentro el proyecto '$q' (pasá la ruta, o bk open para ver los de Orca)"
  if [ "$DRY" -eq 1 ]; then info "(dry-run: mostraría $dir en Orca)"; return 0; fi
  or_cli worktree activate --worktree "path:$dir" --json >/dev/null 2>&1 || die "Orca no abrió $dir (¿está en Orca ese proyecto?)"
  info "→ $(project_of "$dir") en Orca"
}

# or_screen <handle>: lo que muestra su pantalla, con las filas cortadas al ancho de la terminal (tailRows[i].wrapped) unidas
# a la anterior (igual que _or_unwrap de lib/agents.py): un pie de menú partido en dos filas se sigue
# reconociendo (open_menu de bk say). Falla, sin imprimir nada, si no se pudo leer bien: Orca no responde, la pantalla no
# es una lista de filas, o tail y tailRows no tienen el mismo largo (no se pueden unir). Una pantalla en blanco es legible.
# or_type <handle> <texto>: escribirlo y Enter.
or_screen() {
  local raw; raw=$(or_cli terminal read --terminal "$1" --screen --json 2>/dev/null) || return 1
  jq -r '
    .result.terminal as $t
    | if ($t.tail | type) != "array" then error("pantalla ilegible") else . end
    | ($t.tail | map(tostring)) as $rows
    | (if ($t.tailRows | type) == "array" then
         (if ($t.tailRows | length) == ($rows | length) then $t.tailRows else error("tail y tailRows de distinto largo") end)
       else [] end) as $i
    | reduce range(0; $rows | length) as $n ([];
        if ($i | length) > 0 and $n > 0 and ($i[$n] | type) == "object" and $i[$n].wrapped == true and ($rows[$n] | length) > 0
        then .[-1] += ((($i[$n - 1].trailingSpaces // 0) as $g | if ($g | type) == "number" and $g > 0 and $g < 200 then " " * $g else "" end) + $rows[$n])
        else . + [$rows[$n]] end) | .[]' <<<"$raw" 2>/dev/null
}
or_type() { or_cli terminal send --terminal "$1" --text "$2" --enter --json >/dev/null; }


# --- chats (#152): cada chat de bk es una terminal de Orca, en el workspace principal de su proyecto ---

# or_chat_term <nombre>: el handle del chat vivo con esa ventana (proj, proj-2…) o, si no, con ese nombre (bk name)
or_chat_term() {
  local q="$1" rows h
  rows=$(or_terms chat) || return 1
  h=$(awk -F'\t' -v q="$q" '$1 == q {print $2; exit}' <<<"$rows")
  if [ -z "$h" ]; then
    while IFS= read -r h; do
      [ -n "$h" ] && [ "$(or_reg "$h" name)" = "$q" ] && { printf '%s' "$h"; return 0; }
    done < <(cut -f2 <<<"$rows")
    h=""
  fi
  printf '%s' "$h"
}

# or_chat_term_dir <carpeta>: el handle del chat vivo abierto en esa carpeta (vacío si no hay)
or_chat_term_dir() {
  local rows h
  rows=$(or_terms chat) || return 1
  while IFS= read -r h; do
    [ -n "$h" ] && [ "$(or_reg "$h" dir)" = "$1" ] && { printf '%s' "$h"; return 0; }
  done < <(cut -f2 <<<"$rows")
  return 0
}

# or_free <base>: el primer nombre de chat libre: <base>, <base>-2, <base>-3… Falla si Orca no responde: sin saber qué
# chats hay, podría repetir un nombre.
or_free() {
  local rows wins k=2 n="$1"
  rows=$(or_terms chat) || return 1
  wins=$(cut -f1 <<<"$rows")
  while grep -qxF -- "$n" <<<"$wins"; do n="$1-$k"; k=$((k + 1)); done
  printf '%s' "$n"
}

# or_chat <nombre> <carpeta> <proyecto>: un chat nuevo (el proveedor de BK_CHAT_PROVIDER, o WS_CHAT_CMD si quien llama trae
# el comando) en una terminal de Orca, en el workspace de <carpeta> (o en el del proyecto, si Orca no la conoce).
# BK_WS_NAME le pone nombre; OR_TITLE, el título de la pestaña si no hay nombre. OR_KEEP: la terminal toma un resumen
# al arrancar, y si falla el registro no se cierra.
or_chat() {
  local OR_CHAT=1
  local OR_TITLE="${OR_TITLE:-}"   # el título de este chat no se le queda a otro lanzamiento del mismo proceso
  local ws="$1" dir="$2" top="$3" provider="${BK_CHAT_PROVIDER:-cc}" ap="" launch="${WS_CHAT_CMD:-}" CTA=() kv envv=() out h="" wt acct="" title
  [ "$provider" != claude ] || provider=cc
  case "$provider" in cc) ap=claude ;; codex) ap=codex ;; esac
  [ -z "$ap" ] || account_args "$ap"
  [ -n "$launch" ] || die "falta el comando del chat (bk chat lo elige con el proveedor)"   # choose_chat_provider lo deja siempre
  for kv in "${CTA[@]+"${CTA[@]}"}"; do envv+=(-e "$kv"); done
  [ -z "$ap" ] || acct=$(account_of "$ap")
  or_live >/dev/null || die "Orca no responde: no abro el chat $ws (podría quedar duplicado)"
  title="${BK_WS_NAME:-${OR_TITLE:-$ws}}"
  OR_TITLE="$title" out=$(or_launch "$ws" "$dir" "$launch" -e "BK_PROJECT=$top" "${envv[@]+"${envv[@]}"}") || exit 1
  h=${out%%$'\t'*}; wt=${out#*$'\t'}
  if ! or_reg_add "$h" chat "$ws" "$(project_of "$top")" chat "" "$acct" "$dir" "$wt" \
     || ! or_reg_edit '.[$h] += {provider: $p} + (if $n != "" then {name: $n} else {} end)' --arg h "$h" --arg p "$provider" --arg n "${BK_WS_NAME:-}"; then
    # Con un resumen (OR_KEEP), la terminal ya lo tomó y se llevó el único archivo: cerrarla lo perdería
    [ -z "${OR_KEEP:-}" ] || die "no pude anotar el chat $ws en el registro de bk: la terminal $h queda abierta, con el resumen. No la cierres"
    or_cli terminal close --terminal "$h" --json >/dev/null 2>&1 || true
    die "no pude abrir el chat $ws en Orca"
  fi
  info "chat $ws → Orca, $(basename "$wt")"
}

# or_chat_cmd [opciones]: bk chat con Orca
or_chat_cmd() {
  local loose=0 branch="" want_branch=0 from="" top name dir=""
  while [ $# -gt 0 ]; do
    case "$1" in
      --suelto) loose=1; shift ;;
      --proveedor) export BK_CHAT_PROVIDER="${2:?--proveedor necesita un proveedor (agy, codex, cc o cursor)}"; shift 2 ;;
      --desde) from="${2:-}"; [ -n "$from" ] || die "bk chat --desde <chat|sesión>   (los resumenes listos: bk handoff --listos)"; shift 2 ;;
      --nombre) export BK_WS_NAME="${2:?--nombre necesita un nombre}"; shift 2 ;;
      --rama) want_branch=1; branch="${2:-}"; if [ $# -ge 2 ]; then shift 2; else shift; fi ;;
      --carpeta) dir="${2:?--carpeta necesita una carpeta}"; shift 2 ;;
      *) break ;;
    esac
  done
  need_orca
  [ "${BK_PROJECT:-}" != "$HOME/.bk/chats" ] || loose=1   # desde un chat suelto, otro chat suelto
  if [ -n "$from" ]; then or_chat_from "$from"; return; fi
  choose_chat_provider || die "no se eligió proveedor para el chat"
  if [ -n "$dir" ]; then
    # Un chat en esa carpeta (el worktree de una rama): su workspace, y si ya hay uno ahí lo muestra
    [ -d "$dir" ] || die "no existe la carpeta $dir"
    dir=$(cd "$dir" && pwd -P); top=$(project_top "$dir"); name="$(project_of "$top")-$(basename "$dir")"
    [ "$DRY" -eq 1 ] && { info "(dry-run: abriría el chat $name en Orca, en $dir)"; return 0; }
    local t; t=$(or_chat_term_dir "$dir") || exit 1
    [ -z "$t" ] || { or_go "$t"; info "→ $(or_reg "$t" win) (ya estaba abierto)"; return; }
    name=$(or_free "$name") || exit 1   # dos carpetas con el mismo nombre no repiten el nombre del chat
    or_chat "$name" "$dir" "$top"; return
  fi
  if [ "$loose" = 1 ]; then
    # Chat sin proyecto: en una carpeta propia (~/.bk/chats), así Claude no lee tu home ni pide confiar en ella.
    # Orca lo abre en el workspace del proyecto de acá (esa carpeta no es de ninguno).
    top="$HOME/.bk/chats"
    [ "$DRY" -eq 1 ] && { info "(dry-run: abriría un chat sin proyecto en $top)"; return 0; }
    mkdir -p "$top"
    # el ancla: el workspace de este chat (si es un chat de bk) o el del proyecto de acá
    local anchor="" free; [ -z "${ORCA_TERMINAL_HANDLE:-}" ] || anchor=$(or_reg "$ORCA_TERMINAL_HANDLE" wt)
    [ -n "$anchor" ] || anchor=$(project_top "$PWD")
    free=$(or_free suelto) || exit 1
    OR_ANCHOR="$anchor" or_chat "$free" "$top" "$top"; return
  fi
  top=$(project_top "${BK_PROJECT:-$PWD}"); name=$(project_of "$top")
  if [ "$want_branch" = 1 ]; then
    # Una rama aparte: su worktree y su chat (<proyecto>-<rama>), para varios cambios del proyecto sin pisarse
    chat_branch_wt "$top" "$branch"
    [ "$DRY" -eq 1 ] && { info "(dry-run: abriría el chat $name-$CHAT_SLUG en Orca, en $CHAT_WT)"; return 0; }
    local t2; t2=$(or_chat_term_dir "$CHAT_WT") || exit 1
    [ -z "$t2" ] || { or_go "$t2"; info "→ $(or_reg "$t2" win) (ya estaba abierto)"; return; }
    local nm; nm=$(or_free "$name-$CHAT_SLUG") || exit 1
    or_chat "$nm" "$CHAT_WT" "$top"; return
  fi
  # Otro chat del proyecto: una terminal más en su workspace principal (proj, proj-2, proj-3…)
  [ "$DRY" -eq 1 ] && { info "(dry-run: abriría otro chat en el workspace de $name en Orca)"; return 0; }
  local free; free=$(or_free "$name") || exit 1
  or_chat "$free" "$top" "$top"
}

# shellcheck disable=SC2089,SC2090  # WS_CHAT_CMD es un comando de shell con comillas, para bash -c: no un array
# or_chat_from <chat|sesión>: un chat nuevo del mismo proyecto que arranca con el resumen que dejó otro (lib/handoff.py).
# El resumen va como argumento de claude y el chat nuevo lo borra al tomarlo.
or_chat_from() {
  local q="$1" row sid dir acct old top name ws provider cx oldt="" hand="" title="" _status=""
  row=$(python3 "$WS/lib/handoff.py" find "$q") \
    || die "no hay un resumen listo de «${q}» (bk handoff $q lo pide; los listos: bk handoff --listos)"
  IFS=$'\t' read -r sid dir acct provider old <<<"$row"
  provider="${provider:-claude}"
  [ -d "$dir" ] || die "la carpeta del resumen ya no existe: $dir"
  top=$(project_top "$dir"); name=$(project_of "$top")
  [ -z "${BK_ACCOUNT:-}" ] || acct="$BK_ACCOUNT"   # bk --account X chat --desde abra: manda la que pediste
  export BK_ACCOUNT="$acct"
  if [ "$provider" = codex ]; then
    BK_CHAT_PROVIDER=codex; cx=$(codex_launch chat)
    WS_CHAT_CMD="p=\$(python3 $(sq "$WS/lib/handoff.py") take $(sq "$sid")) && exec $cx \"\$p\" || exec $cx"
  else
    BK_CHAT_PROVIDER=cc
    WS_CHAT_CMD="p=\$(python3 $(sq "$WS/lib/handoff.py") take $(sq "$sid")) && exec claude -- \"\$p\" || exec claude"
  fi
  export BK_CHAT_PROVIDER WS_CHAT_CMD
  [ "$DRY" -eq 1 ] && { printf '%s\t%s\t%s\t%s\n' "$(or_free "$name")" "$dir" "$acct" "$WS_CHAT_CMD"; return; }
  # Sigue siendo el mismo trabajo: el chat nuevo nace con el nombre del viejo (o, sin nombre, con el título del resumen)
  [ -z "$old" ] || oldt=$(or_chat_term "$old") || exit 1
  [ -z "$oldt" ] || hand=$(or_reg "$oldt" name)
  { IFS= read -r title; IFS= read -r _status; } < <(python3 "$WS/lib/handoff.py" brief "$sid" 2>/dev/null) || true
  if [ -n "$hand" ] && [ -z "${BK_WS_NAME:-}" ]; then BK_WS_NAME="$hand"; elif [ -n "$title" ]; then OR_TITLE="$title"; fi
  ws=$(or_free "$name") || exit 1
  # Un chat suelto (su carpeta no es de ningún workspace de Orca): el nuevo va al workspace donde estaba el viejo
  if [ "$dir" = "$HOME/.bk/chats" ]; then
    OR_ANCHOR=""; [ -z "$oldt" ] || OR_ANCHOR=$(or_reg "$oldt" wt)
    [ -n "$OR_ANCHOR" ] || OR_ANCHOR=$(project_top "$PWD")
    export OR_ANCHOR
  fi
  OR_KEEP=1 or_chat "$ws" "$dir" "$top"
  info "→ $ws sigue desde ${old:-$sid}, con la cuenta $acct. El chat viejo queda abierto: cerralo cuando quieras"
}

# or_name ["nombre" | -]: el nombre del chat de esta terminal (el registro y el título de su pestaña)
or_name() {
  local h="${ORCA_TERMINAL_HANDLE:-}"
  [ -n "$h" ] && [ "$(or_reg "$h" kind)" = chat ] || die "bk name va desde un chat de bk en Orca"
  if [ $# -eq 0 ]; then or_reg "$h" name; return; fi
  if [ "$1" = - ]; then
    or_cli terminal rename --terminal "$h" --json >/dev/null 2>&1 || die "Orca no renombró el chat"
    or_reg_edit 'del(.[$h].name)' --arg h "$h" || true
    info "sin nombre: $(or_reg "$h" win)"; return
  fi
  or_cli terminal rename --terminal "$h" --title "$*" --json >/dev/null 2>&1 || die "Orca no renombró el chat"
  or_reg_edit '.[$h].name = $n' --arg h "$h" --arg n "$*" || die "no pude anotar el nombre del chat"
  info "$(or_reg "$h" win) se llama «$*»"
}

# --- terminal rápida (bk term, #155): una terminal de Orca con una shell, en el workspace de esa carpeta ---

# or_term <carpeta>: la terminal rápida de esa carpeta. Si ya hay una viva (kind term en el registro), la muestra; si no,
# abre una, titulada term, en el workspace de la carpeta (o, si Orca no lo conoce, en el del proyecto, con cd). Sin comando:
# es la shell de siempre de Orca. Si Orca no responde, no abre otra: podría quedar duplicada.
or_term() {
  local dir h="" wt out rows t tries win
  need_orca
  dir=$(cd "${1:-$PWD}" 2>/dev/null && pwd -P) || die "no existe la carpeta ${1:-$PWD}"
  if [ "$DRY" -eq 1 ]; then info "(dry-run: abriría una terminal rápida en $dir en Orca)"; return 0; fi
  rows=$(or_terms term) || exit 1
  while IFS= read -r t; do
    [ -n "$t" ] && [ "$(or_reg "$t" dir)" = "$dir" ] && { or_go "$t"; return; }
  done < <(cut -f2 <<<"$rows")
  tries=("$dir"); [ "$(project_top "$dir")" = "$dir" ] || tries+=("$(project_top "$dir")")
  for wt in "${tries[@]}"; do
    out=$(or_cli terminal create --worktree "path:$wt" --title term --json 2>/dev/null) || true   # el error de Orca sale en el JSON
    h=$(jq -r '.result.terminal.handle // empty' <<<"$out" 2>/dev/null)
    [ -z "$h" ] || break
  done
  [ -n "$h" ] || die "Orca no creó la terminal rápida: $(jq -r '.error.message // empty' <<<"$out" 2>/dev/null)"
  win="term-$(project_of "$dir")"; [ "$dir" = "$(project_top "$dir")" ] || win+="-$(basename "$dir")"   # una ventana por carpeta
  or_reg_add "$h" term "$win" "$(project_of "$dir")" term "" "" "$dir" "$wt" \
    || { or_cli terminal close --terminal "$h" --json >/dev/null 2>&1 || true; die "no pude anotar la terminal rápida en el registro de bk"; }
  # llegó a una carpeta que Orca no tiene como workspace: la shell abre en el del proyecto, y el cd la lleva a la carpeta
  [ "$wt" = "$dir" ] || or_type "$h" "cd $(sq "$dir")" || info "(no pude mandarle el cd a la terminal: está en $wt, hacé cd $(sq "$dir"))"
  info "terminal rápida → Orca, $(basename "$wt")"
}
