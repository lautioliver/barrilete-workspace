#!/usr/bin/env python3
"""Un `orca` falso para los tests del backend Orca (lib/orca.sh). Guarda sus terminales en $OR_FAKE/state.json y anota
cada llamada, con sus argumentos separados por espacios, en $OR_FAKE/log. Imprime JSON como `orca … --json`:
{"ok": true, "result": …}. Una terminal es {handle, title, worktreePath, command}.

  terminal create --worktree path:<dir> --title <t> --command <c> [--json]   crea una (handle term_<n>)
  terminal list [--json]                                                     las vivas
  terminal close --terminal <h>                                              la cierra (falla si no existe)
  terminal focus|switch --terminal <h>                                       ok si existe
  terminal read --terminal <h> [--screen]                                    su "pantalla" ($OR_FAKE/screen-<h>) en tail
  terminal send --terminal <h> --text <t> [--enter]                          ok si existe
  terminal rename --terminal <h> [--title <t>]                               cambia el título (sin --title, lo borra)
  worktree set|activate …, worktree list                                     ok; list: $OR_FAKE/worktrees.json o []
Con $OR_FAKE/list-falla, `terminal list` falla: si dice "siempre", siempre; si dice "tras-create", desde el próximo create;
si dice "una-vez", solo la próxima consulta.
En la pantalla, una línea que empieza con "~~" es la continuación de la anterior (una fila cortada al ancho de la terminal):
sale con tailRows[i].wrapped = true, como Orca, y cada fila sin sus espacios del final (trailingSpaces). Con
$OR_FAKE/rawtail-<h>, su contenido (JSON) es el tail tal cual (null, un número…); con $OR_FAKE/rawrows-<h>, el de tailRows.
Con $OR_FAKE/read-falla, `terminal read` falla (Orca no responde).
Una terminal huérfana (Orca se reinició) viene con worktreePath vacío y su ruta en worktreeId ("<repo>::<ruta>").
  repo show --repo path:<dir>                                                si muestra los worktrees que no creó Orca:
                                                                             $OR_FAKE/visibilidad (show, hide) o show
Un worktree de $OR_FAKE/reject (una ruta por línea) hace fallar `terminal create` ahí (Orca no lo conoce).
"""
import json, os, sys

D = os.environ["OR_FAKE"]
STATE = os.path.join(D, "state.json")


def opt(args, name):
    return args[args.index(name) + 1] if name in args and args.index(name) + 1 < len(args) else None


def load():
    try:
        with open(STATE) as f:
            return json.load(f)
    except (OSError, ValueError):
        return {"n": 0, "terminals": []}


def save(st):
    with open(STATE, "w") as f:
        json.dump(st, f)


def list_fails():
    try:
        with open(os.path.join(D, "list-falla")) as f:
            return f.read().strip()
    except OSError:
        return ""


def ok(result):
    print(json.dumps({"ok": True, "result": result}))
    sys.exit(0)


def fail(msg):
    print(json.dumps({"ok": False, "error": {"code": "not_found", "message": msg}}))
    sys.exit(1)


def main(a):
    os.makedirs(D, exist_ok=True)
    with open(os.path.join(D, "log"), "a") as f:
        f.write(" ".join(a) + "\n")
    st = load()
    live = {t["handle"]: t for t in st["terminals"]}
    if a[:2] == ["terminal", "create"]:
        wt = (opt(a, "--worktree") or "").removeprefix("path:")
        try:
            rejected = open(os.path.join(D, "reject")).read().split("\n")
        except OSError:
            rejected = []
        if wt in rejected:
            fail(f"no worktree for path:{wt}")
        st["n"] += 1
        t = {"handle": f"term_{st['n']}", "title": opt(a, "--title") or "", "worktreePath": wt,
             "command": opt(a, "--command") or ""}
        st["terminals"].append(t)
        save(st)
        if list_fails() == "tras-create":
            with open(os.path.join(D, "list-falla"), "w") as f:
                f.write("siempre")
        ok({"terminal": {"handle": t["handle"]}})
    if a[:2] == ["terminal", "list"]:
        if list_fails() == "siempre":
            fail("runtime_unavailable")
        if list_fails() == "una-vez":
            os.remove(os.path.join(D, "list-falla"))
            fail("runtime_unavailable")
        ok({"terminals": st["terminals"]})
    if a[:1] == ["terminal"] and a[1:2] and a[1] in ("close", "focus", "switch", "read", "send", "rename"):
        h = opt(a, "--terminal")
        if h not in live:
            fail(f"no terminal {h}")
        if a[1] == "rename":
            live[h]["title"] = opt(a, "--title") or ""
            save(st)
        if a[1] == "close":
            st["terminals"] = [t for t in st["terminals"] if t["handle"] != h]
            save(st)
        if a[1] == "read":   # como Orca: las líneas en tail (con --screen, lo que se ve)
            if os.path.exists(os.path.join(D, "read-falla")):
                sys.stderr.write("orca: no responde\n")
                sys.exit(1)
            try:
                text = open(os.path.join(D, f"screen-{h}")).read()
            except OSError:
                text = ""
            rows, info = [], []
            for l in text.splitlines():
                wrapped = l.startswith("~~")
                l = l[2:] if wrapped else l
                rows.append(l.rstrip())
                info.append({"wrapped": wrapped, "trailingSpaces": len(l) - len(l.rstrip())})
            term = {"handle": h, "tail": rows, "tailRows": info, "truncated": False}
            try:
                term["tail"] = json.load(open(os.path.join(D, f"rawtail-{h}")))
                del term["tailRows"]
            except (OSError, ValueError):
                pass
            try:
                term["tailRows"] = json.load(open(os.path.join(D, f"rawrows-{h}")))
            except (OSError, ValueError):
                pass
            ok({"terminal": term})
        ok({"terminal": {"handle": h}})
    if a[:1] == ["worktree"]:
        if a[1:2] == ["list"]:
            try:
                ok({"worktrees": json.load(open(os.path.join(D, "worktrees.json")))})
            except (OSError, ValueError):
                ok({"worktrees": []})
        ok({})
    if a[:2] == ["repo", "show"]:
        try:
            vis = open(os.path.join(D, "visibilidad")).read().strip()
        except OSError:
            vis = "show"
        ok({"repo": {"externalWorktreeVisibility": vis}})
    fail("orca falso: no sé " + " ".join(a))


if __name__ == "__main__":
    main(sys.argv[1:])
