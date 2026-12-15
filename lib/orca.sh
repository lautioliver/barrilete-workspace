# shellcheck shell=bash
# shellcheck disable=SC2016  # los filtros de jq van entre comillas simples: sus $h, $k… son de jq, no de bash
# bk sobre Orca en vez de tmux o Herdr (lo carga bin/bk; se elige con `bk backend orca`, épica #149).
# Cada agente es una terminal de Orca en el workspace de su worktree (<repo>-wt/N), vinculado a su issue y colgado
# del workspace principal; así se ve en la barra de Orca y el panel Épicas lo reconoce. Todo pasa por la CLI de Orca
# (`orca terminal create|list|read|send|close|focus`, `orca worktree set|activate`), con --json.
# Orca no deja etiquetar terminales: lo que en Herdr eran etiquetas bk.* vive en un registro propio,
# ~/.cache/bk/orca/terminals.json: {"<handle>": {kind, win, project, role, ref, account, dir, ts}}. El "pane" de bk
# es el handle de la terminal (term_…), el mismo que Orca pone en ORCA_TERMINAL_HANDLE.
# Si Orca no responde, las consultas lo dicen y fallan: no es lo mismo que no tener agentes.
OR_BIN="${BK_ORCA:-orca}"
OR_REG="${BK_ORCA_REG:-$HOME/.cache/bk/orca/terminals.json}"

or_cli() { "$OR_BIN" "$@"; }

need_orca() {
  command -v "$OR_BIN" >/dev/null || die "falta orca, la CLI de Orca (abrí Orca, o volvé a tmux: bk backend tmux)"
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

# or_agents: "ventana<TAB>handle<TAB>proyecto<TAB>rol<TAB>ref" de cada agente del registro que sigue vivo en Orca, en
# el mismo workspace donde se abrió (un handle que ahora es de otra terminal no cuenta). Falla y avisa si Orca no responde.
or_agents() {
  local live
  [ -s "$OR_REG" ] || return 0
  live=$(or_live) || { or_mute; return 1; }
  jq -r --argjson live "$live" \
    'to_entries[] | select(.value.kind == "agent" and (.key as $h | $live | has($h))
                           and ((.value.wt // "") == "" or $live[.key] == "" or $live[.key] == .value.wt))
     | [.value.win, .key, .value.project, .value.role, .value.ref] | @tsv' "$OR_REG" 2>/dev/null || true
}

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

# or_launch <ventana> <carpeta> <comando de shell> [-e VAR=valor …]: el agente en una terminal nueva de Orca, en el
# workspace de su carpeta (si Orca no lo conoce, en el del proyecto, con cd). Imprime "handle<TAB>worktree de Orca".
# La shell de la terminal queda abierta cuando el agente termina, para leer lo último, y --keep-open la deja viva
# aunque se cierre la terminal de quien lanzó (un agente de Orca que corre bk run).
or_launch() {
  local win="$1" dir="$2" full="$3" kv envv=() cmd out h="" wt top; shift 3
  for kv in "$@"; do [ "$kv" = -e ] || envv+=("$(sq "$kv")"); done
  cmd="cd $(sq "$dir") && env BK_BACKEND=orca ${envv[*]+"${envv[*]}"} bash -c $(sq "$full")"
  top=$(project_top "$dir")
  for wt in "$dir" "$top"; do
    out=$(or_cli terminal create --worktree "path:$wt" --title "$win" --command "$cmd" --keep-open --json 2>/dev/null) || out=""
    h=$(jq -r '.result.terminal.handle // empty' <<<"$out" 2>/dev/null)
    [ -z "$h" ] && [ "$wt" != "$top" ] || break
  done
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

# or_ls: los agentes de bk en Orca (los del registro que siguen vivos)
or_ls() {
  local rows; rows=$(or_agents 2>/dev/null) || { or_mute; return 0; }
  [ -n "$rows" ] || { echo "sin agentes en Orca"; return 0; }
  { printf 'VENTANA\tTERMINAL\tPROYECTO\tROL\tREF\n'; printf '%s\n' "$rows" | awk -F'\t' -v OFS='\t' '{for (i = 1; i <= 5; i++) if ($i == "") $i = "-"; print}'; } \
    | column -t -s $'\t'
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

# or_screen <handle>: lo que muestra su pantalla. or_type <handle> <texto>: escribirlo y Enter.
or_screen() { or_cli terminal read --terminal "$1" --screen --json 2>/dev/null | jq -r '.result.terminal.tail[]?' 2>/dev/null || true; }
or_type() { or_cli terminal send --terminal "$1" --text "$2" --enter --json >/dev/null; }

# (provisorio, para el rojo de #152: todavía no hacen nada)
or_chat_cmd() { :; }
or_name() { :; }
or_handoff() { :; }
