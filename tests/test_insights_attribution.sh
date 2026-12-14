#!/usr/bin/env bash
# bk insights attribute (#106, ADR-004 del workspace): atribuir cada sesión a tarea, rol y PR con su nivel de confianza.
# Todo va a HOME, XDG_STATE_HOME y BK_TASKS_DIR temporales, con tareas y sesiones de fixture generadas acá.
set -u
HERE="$(cd "$(dirname "$0")" && pwd)"; ROOT="$(dirname "$HERE")"
TMP=$(cd "$(mktemp -d)" && pwd -P)
cleanup() { rm -rf "$TMP"; }
# shellcheck disable=SC1091  # tap.sh se carga en tiempo de ejecución
. "$ROOT/scripts/agents/tap.sh"
tap_begin "tests/test_insights_attribution.sh"
tap_at_exit cleanup
check_eq() { local r=0; [ "$1" = "$2" ] || r=1; tap_check "$r" "$3" "got '$1', want '$2'"; }   # el id es el tercero, literal

unset TMUX TMUX_PANE BK_ACCOUNT BK_BACKEND BK_TASK_DIR
export BK_BACKEND=tmux   # su backend, no el de por defecto (lib/checks.sh corre con BK_TEST_STRICT=1, #150)
out=""   # lo llena tap_run
export PYTHONPYCACHEPREFIX="$TMP/pycache" ROOT
export HOME="$TMP/home" XDG_STATE_HOME="$TMP/state" BK_TASKS_DIR="$TMP/tasks"
mkdir -p "$HOME" "$XDG_STATE_HOME" "$BK_TASKS_DIR"
STORE="$ROOT/lib/insights_store.py"

# mk.py: tareas y sesiones de fixture (solo metadatos; el texto del prompt lleva un secreto que no puede llegar al store)
cat >"$TMP/mk.py" <<'PY'
import json, os, sys
home, tasks = os.environ["HOME"], os.environ["BK_TASKS_DIR"]
def task(tid, wt, created, closed=None, ref=None, pr=None, role="implementer"):
    d = os.path.join(tasks, "proj", tid); os.makedirs(d, exist_ok=True)
    t = {"id": tid, "project": "proj", "role": role, "status": "completed" if closed else "in_progress",
         "created": created, "worktree": wt}
    if closed: t["closed"] = closed
    if ref: t["ref"] = ref
    if pr: t["pr"] = pr
    json.dump(t, open(os.path.join(d, "task.json"), "w"))
def row(sid, mid, ts, cwd, branch=None, extra=None):
    e = {"type": "assistant", "sessionId": sid, "timestamp": ts, "cwd": cwd,
         "message": {"id": mid, "model": "claude-opus-5-5", "content": [{"type": "text", "text": "[omitido]"}],
                     "usage": {"input_tokens": 1, "output_tokens": 2, "cache_creation_input_tokens": 0, "cache_read_input_tokens": 0}}}
    if branch: e["gitBranch"] = branch
    e.update(extra or {})
    return json.dumps(e)
def user(sid, ts, cwd, text, branch=None):
    e = {"type": "user", "sessionId": sid, "timestamp": ts, "cwd": cwd, "message": {"role": "user", "content": text}}
    if branch: e["gitBranch"] = branch
    return json.dumps(e)
def session(sid, cwd, first, times, prompt=None, branch=None, sub=None):
    base = os.path.join(home, ".claude", "projects", "-" + cwd.strip("/").replace("/", "-")); os.makedirs(base, exist_ok=True)
    lines = [user(sid, first, cwd, prompt or "hola SECRETO-PROMPT", branch)]
    lines += [row(sid, f"{sid}-m{i}", t, cwd, branch) for i, t in enumerate(times)]
    open(os.path.join(base, sid + ".jsonl"), "w").write("\n".join(lines) + "\n")
    if sub:   # un subagente: su sessionId es el de la sesión madre, su cwd y su rama son otros
        os.makedirs(os.path.join(base, sid, "subagents"), exist_ok=True)
        open(os.path.join(base, sid, "subagents", "agent-x.jsonl"), "w").write(
            row(sid, f"{sid}-sub", times[0], "/w/other", "claude/999-otro", {"isSidechain": True, "agentId": "x"}) + "\n")
D = "2026-11-20T"
if sys.argv[1] == "base":
    task("101-implementer", "/w/wt/101", D + "10:00:00.000Z", D + "12:00:00.000Z", ref="#101", pr=201)
    task("102-implementer", "/w/wt/102", D + "10:00:00.000Z", D + "12:00:00.000Z", ref="#102")
    task("102-implementer~2", "/w/wt/102", D + "11:00:00.000Z", ref="#102")
    session("s-task", "/w/wt/101", D + "10:30:00.000Z", [D + "10:30:01.000Z", D + "10:45:00.000Z"], sub=True)
    session("s-late", "/w/wt/101", D + "12:30:00.000Z", [D + "12:30:01.000Z"], prompt="/implement-issue 101")
    session("s-late-wt", "/w/wt/101", D + "12:40:00.000Z", [D + "12:40:01.000Z"])
    session("s-late-br", "/w/wt/101", D + "12:50:00.000Z", [D + "12:50:01.000Z"], branch="claude/101-fix")
    session("s-overlap", "/w/wt/102", D + "11:30:00.000Z", [D + "11:30:01.000Z"])
    session("s-cmd", "/w/free", D + "09:00:00.000Z", [D + "09:00:01.000Z"], prompt="/implement-issue 77 SECRETO-PROMPT")
    session("s-rev", "/w/free2", D + "09:10:00.000Z", [D + "09:10:01.000Z"],
            prompt="<command-name>/review-pr</command-name> <command-message>review-pr</command-message> <command-args>12</command-args>")
    session("s-branch", "/w/free3", D + "09:20:00.000Z", [D + "09:20:01.000Z"], branch="claude/55-foo")
    session("s-none", "/w/free4", D + "09:30:00.000Z", [D + "09:30:01.000Z"])
if sys.argv[1] == "more":   # una tarea nueva cubre lo que antes no tenía evidencia
    task("103-implementer", "/w/free4", D + "09:00:00.000Z", D + "10:00:00.000Z", ref="#103", pr=203)
if sys.argv[1] == "extra":   # revisión de código: carpeta dentro del repo y primer mensaje de metadatos
    task("301-implementer", "/w/wt/301", D + "09:00:00.000Z", D + "12:00:00.000Z", ref="#301", pr=401)
    t = json.load(open(os.path.join(tasks, "proj", "301-implementer", "task.json"))); t["repo"] = "/w/r"
    json.dump(t, open(os.path.join(tasks, "proj", "301-implementer", "task.json"), "w"))
    session("s-rev201", "/w/free5", D + "13:00:00.000Z", [D + "13:00:01.000Z"], prompt="/review-pr 201")
    session("s-sub301", "/w/r/lib", D + "10:00:00.000Z", [D + "10:00:01.000Z"], branch="claude/301-x")
    base = os.path.join(home, ".claude", "projects", "-w-meta"); os.makedirs(base, exist_ok=True)
    meta = user("s-meta", D + "08:00:00.000Z", "/w/meta", "<local-command-caveat>[omitido]</local-command-caveat>", "main")
    meta = json.dumps(dict(json.loads(meta), isMeta=True))
    cmd = user("s-meta", D + "08:00:01.000Z", "/w/meta", "<command-name>/review-pr</command-name> <command-args>42</command-args>", "main")
    open(os.path.join(base, "s-meta.jsonl"), "w").write("\n".join([meta, cmd, row("s-meta", "s-meta-m0", D + "08:00:02.000Z", "/w/meta", "main")]) + "\n")
if sys.argv[1] == "rm":
    os.remove(os.path.join(home, ".claude", "projects", "-w-wt-101", "s-task.jsonl"))
PY
# q.py: lo vigente de attribution_links, o "nodb"/"err:" si falta (el caso lo compara y falla, no crashea)
cat >"$TMP/q.py" <<'PY'
import os, sqlite3, sys
db = os.path.join(os.environ["XDG_STATE_HOME"], "bk", "insights", "usage.db")
def v(x): return "null" if x is None else str(x)
def run(a):
    if not os.path.exists(db): return "nodb"
    c = sqlite3.connect(db)
    if a[0] == "cols":
        return ",".join(sorted(r[1] for r in c.execute("pragma table_info(attribution_links)")))
    if a[0] == "cur":   # sesión -> level|method|task|role|issue|pr
        r = c.execute("select level, method, task_id, role, issue, pr from attribution_links where session_id = ? and superseded_at is null", (a[1],)).fetchall()
        return "none" if not r else "\n".join("|".join(v(x) for x in x) for x in r)
    if a[0] == "evidence":
        return c.execute("select evidence from attribution_links where session_id = ? and superseded_at is null", (a[1],)).fetchone()[0]
    if a[0] == "noevidence":
        return str(c.execute("select count(*) from attribution_links where evidence is null or trim(evidence) = ''").fetchone()[0])
    if a[0] == "rows":
        return str(c.execute("select count(*) from attribution_links where session_id like ?", (a[1],)).fetchone()[0])
    if a[0] == "current":
        return str(c.execute("select count(*) from attribution_links where superseded_at is null").fetchone()[0])
    if a[0] == "sessions":
        return ",".join(r[0] for r in c.execute("select distinct session_id from attribution_links order by 1"))
    if a[0] == "badlevel":   # un level fuera de direct/inferred/unattributed tiene que rechazarse
        try:
            c.execute("insert into attribution_links (session_id, level, method, evidence, ts) values ('s-bad', 'bogus', 'm', 'e', 't')")
            c.rollback()
            return "accepted"
        except sqlite3.IntegrityError:
            return "rejected"
    if a[0] == "leak":
        return str(open(db, "rb").read().count(a[1].encode()))
    return "?"
try:
    print(run(sys.argv[1:]))
except Exception as e:
    print("err:", type(e).__name__)
PY
tap_run out 0 python3 "$TMP/mk.py" base
tap_run out 0 python3 "$STORE" ingest
tap_run out 0 python3 "$STORE" attribute

tap_run out 0 python3 "$TMP/q.py" cols
check_eq "$out" "evidence,id,issue,level,method,pr,project,role,session_id,superseded_at,task_id,ts" "attribution_links: sus columnas"
tap_run out 0 python3 "$TMP/q.py" cur s-task
check_eq "$out" "inferred|task-window|101-implementer|implementer|101|201" "la sesión dentro de la ventana de la tarea y en su worktree: inferred con tarea, rol, issue y PR"
tap_run out 0 python3 "$TMP/q.py" evidence s-task
case "$out" in *101-implementer*/w/wt/101*) r=0 ;; *) r=1 ;; esac
tap_check "$r" "la evidencia de la tarea nombra la tarea y el worktree" "got '$out'"
tap_run out 0 python3 "$TMP/q.py" noevidence
check_eq "$out" "0" "cada vínculo dice qué evidencia lo sostiene"
tap_run out 0 python3 "$TMP/q.py" cur s-overlap
check_eq "$out" "unattributed|ambiguous|null|null|null|null" "dos tareas en el mismo worktree con horarios solapados: unattributed, no se elige una"
tap_run out 0 python3 "$TMP/q.py" evidence s-overlap
case "$out" in *102-implementer*102-implementer~2*) r=0 ;; *) r=1 ;; esac
tap_check "$r" "el empate nombra las dos tareas" "got '$out'"
tap_run out 0 python3 "$TMP/q.py" cur s-late
r=0; [ "$out" = "inferred|command|101-implementer|implement|101|201" ] || r=1
tap_check "$r" "un /implement-issue N posterior a closed se ata a la tarea sin mirar el horario (decisión 2026-12-02)" "got '$out', want 'inferred|command|101-implementer|implement|101|201'"
tap_run out 0 python3 "$TMP/q.py" cur s-late-br
check_eq "$out" "inferred|branch|101-implementer|implementer|101|201" "una rama del issue posterior a closed se ata a la tarea sin mirar el horario"
tap_run out 0 python3 "$TMP/q.py" cur s-late-wt
check_eq "$out" "unattributed|none|null|null|null|null" "por la carpeta del worktree, lo posterior a closed sigue unattributed"
tap_run out 0 python3 "$TMP/q.py" cur s-cmd
check_eq "$out" "inferred|command|null|implement|77|null" "sin tarea: el primer /implement-issue N da issue N y rol implement"
tap_run out 0 python3 "$TMP/q.py" evidence s-cmd
check_eq "$out" "primer /implement-issue 77" "la evidencia del comando es el comando, sin el resto del prompt"
tap_run out 0 python3 "$TMP/q.py" cur s-rev
check_eq "$out" "inferred|command|null|review|null|12" "el primer /review-pr N (forma <command-name>) da el PR N y rol review"
tap_run out 0 python3 "$TMP/q.py" cur s-branch
check_eq "$out" "inferred|branch|null|null|55|null" "sin tarea ni comando: la rama <algo>/N-… da el issue N, sin rol"
tap_run out 0 python3 "$TMP/q.py" cur s-none
check_eq "$out" "unattributed|none|null|null|null|null" "sin evidencia: unattributed"
tap_run out 0 python3 "$TMP/q.py" sessions
check_eq "$out" "s-branch,s-cmd,s-late,s-late-br,s-late-wt,s-none,s-overlap,s-rev,s-task" "un vínculo por sesión: el subagente hereda la de su sesión madre y no tiene el suyo"
tap_run out 0 python3 "$TMP/q.py" leak SECRETO
check_eq "$out" "0" "el store no guarda lo que dice el prompt"
tap_run out 0 python3 "$TMP/q.py" current
before_rows="$out"

tap_run out 0 python3 "$STORE" attribute
tap_run out 0 python3 "$TMP/q.py" rows "%"
check_eq "$out" "9" "recalcular sin cambios no agrega filas"

tap_run out 0 python3 "$TMP/mk.py" more
tap_run out 0 python3 "$STORE" attribute
tap_run out 0 python3 "$TMP/q.py" cur s-none
check_eq "$out" "inferred|task-window|103-implementer|implementer|103|203" "al aparecer la tarea, el recálculo cambia el vínculo vigente"
tap_run out 0 python3 "$TMP/q.py" rows s-none
check_eq "$out" "2" "el vínculo anterior se conserva en el historial"
tap_run out 0 python3 "$TMP/q.py" current
check_eq "$out" "$before_rows" "una sola fila vigente por sesión"

tap_run out 0 python3 "$TMP/mk.py" rm
tap_run out 0 python3 "$STORE" attribute
tap_run out 0 python3 "$TMP/q.py" cur s-task
check_eq "$out" "inferred|task-window|101-implementer|implementer|101|201" "sin su transcript (borrado a los 30 días) el vínculo se conserva"

tap_run out 0 python3 "$TMP/mk.py" extra
tap_run out 0 python3 "$STORE" ingest
tap_run out 0 python3 "$STORE" attribute
tap_run out 0 python3 "$TMP/q.py" cur s-sub301
check_eq "$out" "inferred|branch|301-implementer|implementer|301|401" "una sesión en una carpeta dentro del repo de la tarea se ata a su tarea por la rama"
tap_run out 0 python3 "$TMP/q.py" cur s-rev201
r=0; [ "$out" = "inferred|command|101-implementer|review|101|201" ] || r=1
tap_check "$r" "un /review-pr N con la tarea implementer de ese PR: el rol sale del comando (review), no de la tarea" "got '$out', want 'inferred|command|101-implementer|review|101|201'"
tap_run out 0 python3 "$TMP/q.py" cur s-meta
check_eq "$out" "inferred|command|null|review|null|42" "un primer mensaje de metadatos no tapa el /review-pr que sigue"
tap_run out 0 python3 "$TMP/q.py" badlevel
check_eq "$out" "rejected" "attribution_links rechaza un level inválido (CHECK)"

tap_done
