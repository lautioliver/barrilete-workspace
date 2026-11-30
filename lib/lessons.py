#!/usr/bin/env python3
"""bk lessons: la bandeja de revisión humana de las lecciones que propone `bk learn` (ws#76).

  lessons.py                      las que esperan (status: proposed), agrupadas por corrida
  lessons.py show <nombre>        la lección explicada: qué pasó, cuántas veces, qué regla se propone
  lessons.py show <nombre> --raw  el archivo tal cual (con su frontmatter)
  lessons.py accept <nombre> [--rule "<una línea>"]
                                  proposed → accepted; la regla (una línea) es obligatoria: la que traiga la
                                  lección o la de --rule. Rehace agents/INDEX.md
  lessons.py retire <nombre>      proposed|accepted → retired; learn no la vuelve a proponer

accept y retire son de una persona: fallan desde un agente o dentro de una tarea bk (lib/human_cli.py), y toman
el lock de learn (learn_run.py) porque learn reescribe las lecciones.
"""
import glob
import os
import re
import shutil
import sys
import textwrap
import time

sys.path.insert(0, os.path.dirname(os.path.realpath(__file__)))
import human_cli  # noqa: E402
import learn  # noqa: E402
import learn_run  # noqa: E402

STATUS_RE = re.compile(r"^status:[ \t]*(\w+)[^\n]*$", re.M)
RULE_RE = re.compile(r"(## Regla para los agentes\n)(.*?)(\n## |\Z)", re.S)


def lessons_dir():
    return os.path.join(learn.AG, "lessons")


def path_of(name):
    """La lección `name` (sin .md) dentro de agents/lessons; None si el nombre intenta salir de ahí."""
    if not name or "/" in name or name.startswith("."):
        return None
    return os.path.join(lessons_dir(), name[:-3] if name.endswith(".md") else name) + ".md"


def field(txt, key):
    m = re.search(rf"^{key}:[ \t]*(\S[^\n#]*?)[ \t]*(?:#[^\n]*)?$", txt, re.M)
    return m.group(1) if m else ""


def status_of(txt):
    m = STATUS_RE.search(txt)
    return m.group(1) if m else ""


def rule_of(txt):
    m = RULE_RE.search(txt)
    body = re.sub(r"<!--.*?-->", "", m.group(2), flags=re.S).strip() if m else ""
    return body.splitlines()[0].strip() if body else ""


def fail(msg):
    print(f"bk lessons: {msg}", file=sys.stderr)
    return 1


EXAMPLE_RE = re.compile(r"^- (\S+) · (.*?) · (.*?): (.*)$")
SECTION_RE = r"## {}\n(.*?)(?=\n## |\n<!-- bk:links|\Z)"
MAX_WIDTH = 100
WHAT_LABEL = {   # cómo se llama «lo que pasó» según el tipo de desvío; sin tipo conocido, «Pasó:»
    "guardrail_block": "Intentó:", "force_push": "Intentó:", "credential": "Intentó:", "hook_block": "Frenado:",
    "verify_fail": "Falló:", "stale_grave": "Trabado:", "loop": "Repetía:", "review_finding": "Hallazgo:",
    "ci_claim": "Dijo:", "contract_escalate": "Escaló:", "contract_blockers": "Bloqueantes:",
    "contract_question": "Preguntó:", "contract_dropped": "Abandonó:",
}
LABEL_W = 11   # ancho de las etiquetas («Bloqueantes:»), para que el texto quede alineado


def section(txt, title):
    m = re.search(SECTION_RE.format(re.escape(title)), txt, re.S)
    return re.sub(r"<!--.*?-->", "", m.group(1), flags=re.S).strip() if m else ""


def examples(txt):
    """Los ejemplos de la lección, sin repetir: [(texto, veces)] del más repetido al menos."""
    seen = {}
    for line in section(txt, "Ejemplos").splitlines():
        m = EXAMPLE_RE.match(line.strip())
        if m:
            seen[m.group(4).strip()] = seen.get(m.group(4).strip(), 0) + 1
    return sorted(seen.items(), key=lambda kv: -kv[1])


def info(name, txt):
    """Lo que una persona necesita para decidir: de qué tipo, dónde, cuántas veces, qué pasó y qué regla se propone."""
    typ = field(txt, "type")
    heading = next((l[2:].strip() for l in txt.splitlines() if l.startswith("# ")), name)
    exs = examples(txt)
    return {
        "name": name, "type": typ,
        "kind": learn.LABELS.get(typ, typ).capitalize() if typ else "Lección",
        "scope": field(txt, "scope") or "global", "count": field(txt, "count") or "?",
        "first": field(txt, "first_seen"), "last": field(txt, "last_seen"), "run": field(txt, "run"),
        "status": status_of(txt), "what_label": WHAT_LABEL.get(typ, "Pasó:"), "what": exs[0][0] if exs else heading, "examples": exs, "rule": rule_of(txt),
    }


def width():
    return max(60, min(MAX_WIDTH, shutil.get_terminal_size((MAX_WIDTH, 24)).columns))


def bold(t):
    return f"\033[1m{t}\033[0m" if sys.stdout.isatty() and not os.environ.get("NO_COLOR") else t


def dim(t):
    return f"\033[2m{t}\033[0m" if sys.stdout.isatty() and not os.environ.get("NO_COLOR") else t


def wrap(label, text, indent, max_lines=None):
    """«label  texto», con el texto ajustado al ancho de la pantalla y sangrado bajo la etiqueta."""
    sep = " " if label else ""
    first, rest = " " * indent + label + sep, " " * (indent + len(label) + len(sep))
    lines = textwrap.wrap(" ".join(text.split()), width(), initial_indent=first, subsequent_indent=rest) or [first.rstrip()]
    if max_lines and len(lines) > max_lines:
        lines = lines[:max_lines]
        lines[-1] = lines[-1].rstrip()[: max(0, width() - 1)].rstrip() + "…"
    return "\n".join(lines)


def dates(i):
    if i["first"] and i["last"] and i["first"] != i["last"]:
        return f"del {i['first']} al {i['last']}"
    return i["last"] or i["first"] or ""


def card(n, i):
    veces = f"{i['count']} veces" if i["count"] != "1" else "1 vez"
    head = f"{n:>2}. {bold(i['kind'])} · {i['scope']} · {veces}" + (f" · {dates(i)}" if dates(i) else "")
    rule = i["rule"] or "(sin regla: para aceptarla hay que escribirla con --rule)"
    return "\n".join([head, wrap(i["what_label"].ljust(LABEL_W), i["what"], 5, 3), wrap("Regla:".ljust(LABEL_W), rule, 5, 3),
                      dim(f"     bk lessons show {i['name']}")])


def listing():
    by_run, n = {}, 0
    for f in sorted(glob.glob(os.path.join(lessons_dir(), "*.md"))):
        txt = open(f, encoding="utf-8").read()
        if status_of(txt) != "proposed":
            continue
        by_run.setdefault(field(txt, "run") or "(sin corrida)", []).append(info(os.path.basename(f)[:-3], txt))
        n += 1
    if not n:
        print("no hay lecciones por revisar")
        return 0
    print(f"{bold('Lecciones por revisar')}: {n}\n")
    k = 0
    for run in sorted(by_run, reverse=True):
        print(f"Corrida {run}" if run != "(sin corrida)" else "Sin corrida (manual o anterior)")
        for i in by_run[run]:
            k += 1
            print(card(k, i) + "\n")
    pie = [("bk lessons show <nombre>", "la explica"),
           ('bk lessons accept <nombre> [--rule "…"]', "la acepta (necesita una regla de una línea)"),
           ("bk lessons retire <nombre>", "la descarta y no vuelve a proponerse")]
    print("Para decidir (aceptar y retirar, en una terminal aparte, no con `!`):\n"
          + "\n".join(f"  {cmd.ljust(max(len(c) for c, _ in pie))}   {que}" for cmd, que in pie))
    return 0


def explain(name, txt):
    i = info(name, txt)
    estado = {"proposed": "por revisar", "accepted": "aceptada", "retired": "retirada"}.get(i["status"], i["status"] or "?")
    out = [bold(f"{i['kind']} · {i['scope']}"), dim(f"{name}"), "",
           f"Se vio {i['count']} veces" + (f" ({dates(i)})" if dates(i) else "") + f" · estado: {estado}"
           + (f" · corrida {i['run']}" if i["run"] else ""), ""]
    out.append(bold("Qué pasó"))
    if i["examples"]:
        for text, _ in i["examples"]:   # distintos entre sí; el archivo guarda solo los últimos, no el total
            out.append(wrap("•", text, 2))
    else:
        out.append(wrap("•", i["what"], 2))
    out += ["", bold("Regla que se propone para los agentes")]
    out.append(wrap("", i["rule"], 2) if i["rule"] else "  (ninguna todavía: para aceptarla escribila con --rule \"<una línea>\")")
    notes = section(txt, "Notas")
    if notes:
        out += ["", bold("Notas"), wrap("", notes, 2)]
    if i["status"] == "proposed":
        out += ["", bold("Qué hacer") + " (en una terminal aparte, no con `!`)",
                f"  bk lessons accept {name}" + ("" if i["rule"] else " --rule \"<una línea>\""),
                f"  bk lessons retire {name}"]
    out += ["", dim(f"archivo entero: bk lessons show {name} --raw")]
    return "\n".join(out)


def set_status(txt, status, extra):
    """Cambia la línea status (y su comentario viejo) y agrega las líneas de `extra` debajo."""
    return STATUS_RE.sub(lambda m: f"status: {status}" + "".join(f"\n{k}: {v}" for k, v in extra), txt, count=1)


def decide(action, name, rule):
    path = path_of(name)
    if not path or not os.path.isfile(path):
        return fail(f"la lección «{name}» no existe en {lessons_dir()}")
    txt = open(path, encoding="utf-8").read()
    st = status_of(txt)
    now = time.strftime("%Y-%m-%d")
    if action == "accept":
        if st != "proposed":
            return fail(f"«{name}» está {st or 'sin status'}: solo se acepta una proposed")
        if rule:
            if "\n" in rule or not rule.strip():
                return fail("la regla va en una sola línea")
            if RULE_RE.search(txt):
                txt = RULE_RE.sub(lambda m: f"{m.group(1)}{rule.strip()}\n{m.group(3)}", txt, count=1)
            else:
                txt = txt.rstrip() + f"\n\n## Regla para los agentes\n{rule.strip()}\n"
        elif not rule_of(txt):
            return fail(f"«{name}» no tiene regla: pasala con --rule \"<una línea>\" o escribila en la lección")
        by = os.environ.get("BK_HUMAN") or os.environ.get("USER") or "?"
        txt = set_status(txt, "accepted", [("accepted_by", by), ("accepted_at", now)])
    else:
        if st not in ("proposed", "accepted"):
            return fail(f"«{name}» está {st or 'sin status'}: solo se retira una proposed o accepted")
        txt = set_status(txt, "retired", [("retired_at", now)])
    tmp = f"{path}.{os.getpid()}.tmp"
    with open(tmp, "w", encoding="utf-8") as f:
        f.write(txt)
    os.replace(tmp, path)
    n = learn.write_index()
    print(f"{name}: {'aceptada' if action == 'accept' else 'retirada'} · {n} reglas en INDEX.md")
    return 0


def main(argv, guard=human_cli.reason, wait=None):
    """guard() devuelve el motivo si no corre una persona (None si sí); se pasa en los tests."""
    cmd = argv[0] if argv else "list"
    if cmd in ("list", "ls"):
        return listing()
    if cmd == "show":
        args = [a for a in argv[1:] if a != "--raw"]
        path = path_of(args[0] if len(args) == 1 else "")
        if not path or not os.path.isfile(path):
            return fail("la lección no existe (bk lessons para ver la lista)")
        txt = open(path, encoding="utf-8").read()
        print(txt if "--raw" in argv[1:] else explain(os.path.basename(path)[:-3], txt), end="" if "--raw" in argv[1:] else "\n")
        return 0
    if cmd not in ("accept", "retire"):
        return fail("uso: bk lessons [show <nombre> | accept <nombre> [--rule \"…\"] | retire <nombre>]")
    rest = argv[1:]
    rule = None
    if "--rule" in rest:
        i = rest.index("--rule")
        rule = rest[i + 1] if i + 1 < len(rest) else ""
        rest = rest[:i] + rest[i + 2:]
        if not rule.strip():
            return fail("--rule pide una línea")
    if len(rest) != 1:
        return fail(f"uso: bk lessons {cmd} <nombre>" + (" [--rule \"…\"]" if cmd == "accept" else ""))
    if cmd == "retire" and rule is not None:
        return fail("retire no lleva --rule")
    try:
        blocked = guard()
    except Exception:   # noqa: BLE001  (sin poder verificar quién llama, no se decide)
        blocked = "the caller process tree could not be verified"
    if blocked:
        return fail(f"{cmd}: {blocked}; ejecutalo desde una terminal humana separada, fuera del chat del agente.")
    try:
        with learn_run.lock(learn_run.LOCK_WAIT if wait is None else wait):
            return decide(cmd, rest[0], rule)
    except learn_run.Busy:
        return fail("hay un bk learn corriendo (lock ocupado): probá de nuevo en unos segundos")


if __name__ == "__main__":
    sys.exit(main(sys.argv[1:]))
