#!/usr/bin/env python3
"""bk lessons: la bandeja de revisión humana de las lecciones que propone `bk learn` (ws#76).

  lessons.py                      las que esperan (status: proposed), agrupadas por corrida
  lessons.py show <nombre>        la lección entera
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
import sys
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


def listing():
    by_run, n = {}, 0
    for f in sorted(glob.glob(os.path.join(lessons_dir(), "*.md"))):
        txt = open(f, encoding="utf-8").read()
        if status_of(txt) != "proposed":
            continue
        by_run.setdefault(field(txt, "run") or "(sin corrida)", []).append((os.path.basename(f)[:-3], txt))
        n += 1
    if not n:
        print("no hay lecciones por revisar")
        return 0
    for run in sorted(by_run, reverse=True):
        print(f"corrida {run}" if run != "(sin corrida)" else "sin corrida (manual o anterior)")
        for name, txt in by_run[run]:
            print(f"  {name}  ({field(txt, 'count') or '?'} veces)  {field(txt, 'scope')}"
                  + ("" if rule_of(txt) else "  [sin regla]"))
    print(f"\n{n} por revisar en {lessons_dir()}\n"
          "  bk lessons show <nombre> · accept <nombre> [--rule \"…\"] · retire <nombre>   (accept/retire: terminal humana)")
    return 0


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
        path = path_of(argv[1] if len(argv) > 1 else "")
        if not path or not os.path.isfile(path):
            return fail("la lección no existe (bk lessons para ver la lista)")
        print(open(path, encoding="utf-8").read(), end="")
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
