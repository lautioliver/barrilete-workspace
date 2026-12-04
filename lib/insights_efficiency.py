"""`bk insights efficiency --unit pr` (ADR-004, #128): consumo, rondas y desvíos por PR mergeado. `bk metrics` es su alias.

Los tokens y el costo ≈ API salen del store de consumo (lib/insights.py), de las sesiones que la atribución ata al PR o a su
issue (attribution_links: `pr` y `issue`); ya no se leen los transcripts. El resto es lo que mostraba `bk metrics`, con las
mismas funciones (lib/metrics.py, lib/deviations.py):

  rondas    reviews publicadas en GitHub (guardadas en pr_outcomes por --refresh) y sesiones de review del PR
  desvíos   eventos de `bk learn` de esas sesiones, y los `contract_*` de su issue
  lecciones PRs empezados antes y después de aceptar cada lección (vault agents/lessons)

Los PRs salen de pr_outcomes, la misma tabla y la misma unidad (I.pr_unit_key) que `bk insights compare`; `--refresh` y `--repo`
significan lo mismo en las dos (lib/insights.py: I.resolve_repo_project). Un PR sin `Closes #N` se une al issue N de su rama
(metrics.BRANCH): lo resuelve `--refresh` al guardarlo en pr_outcomes.issue. Ya no se lee ni se escribe la caché de gh de lib/metrics.py.

La unidad es el PR (decisión 5): un issue con varios PRs es una sola fila, la del último PR mergeado (o, sin ninguno, el último),
que suma las sesiones, las reviews y los desvíos de todos; los PRs cerrados sin merge del issue son retrabajo (`rework_prs`,
y `rework_cost` con lo que costaron las sesiones atadas directo a ellos). Una sesión atada a un issue va a la fila de su issue;
atada a un PR, a la fila de ese PR. Lo que no llega a un PR no se pierde: sale como consumo sin atribuir (sin vínculo) o
atribuido sin PR (un issue que todavía no tiene PR en GitHub). p50 y p90 (rango más cercano) solo con n ≥ 20 PRs mergeados.
"""
import json
import os
import re
import sys
from collections import defaultdict
from datetime import timedelta

HERE = os.path.dirname(os.path.realpath(__file__))
sys.path.insert(0, HERE)
import metrics as M  # noqa: E402

MIN_N = 20   # con menos PRs mergeados no se calculan p50 ni p90


def percentile(values, p):
    """Rango más cercano: el valor en la posición ceil(p/100 · n) de los ordenados."""
    v = sorted(values)
    return v[max(-(-p * len(v) // 100) - 1, 0)]


def anchor(prs):
    """El PR que representa a un grupo: el último mergeado; sin ninguno, el de número mayor."""
    merged = [p for p in prs if p["merged"]]
    return max(merged, key=lambda p: (p["merged"], p["n"])) if merged else max(prs, key=lambda p: p["n"])


def load_entries(conn, args, I):
    """Una entrada por (sesión, proyecto) con su consumo y su vínculo vigente."""
    key = "COALESCE(e.session_id, '') || '|' || COALESCE(e.project, '')"
    totals = I.fold(I.aggregate(conn, args, key), lambda k, d: k)
    links = {r[0]: r[1:] for r in conn.execute(
        "SELECT session_id, role, issue, pr, level FROM attribution_links WHERE superseded_at IS NULL")}
    # el inicio de la sesión es el de todo el store: con --since no se corre al primer evento de la ventana
    starts = dict(conn.execute("SELECT session_id, MIN(occurred_at) FROM usage_events GROUP BY session_id").fetchall())
    out = []
    for label, t in totals.items():
        sid, _, project = label.partition("|")
        role, issue, pr, level = links.get(sid, (None, None, None, "unattributed")) if sid else (None, None, None, "unattributed")
        attributed = level in ("direct", "inferred") and (issue is not None or pr is not None)
        out.append({"sid": sid, "project": project, "t": t, "role": role, "issue": issue, "pr": pr, "attributed": attributed,
                    "start": starts.get(sid)})
    return out


def contract_events(events, in_scope):
    """Bloqueantes/escaladas del contrato: los registra el orquestador, no la sesión del PR → por «issue N» del proyecto."""
    out = defaultdict(list)
    for evs in events.values():
        for e in evs:
            m = re.match(r"issue (\d+):", e.get("detail", ""))
            project = (e.get("project") or "").split("#")[0]
            if e.get("type", "").startswith("contract_") and m and project and in_scope(project):
                out[(project, int(m.group(1)))].append(e)
    return out


def money(xs):
    """Costo ≈ API de las entradas, o None (N/D) si tienen tokens y ninguno con tarifa: nunca 0 por no saber."""
    tokens = sum(x["t"].tokens for x in xs)
    if tokens and tokens == sum(x["t"].unpriced for x in xs):
        return None
    return round(float(sum(x["t"].cost for x in xs)), 2)


def load_prs(conn, args, I, repo_project):
    """Los PRs de pr_outcomes por proyecto, con --repo aplicado: la misma fuente y la misma unidad que bk insights compare."""
    out = defaultdict(list)
    q = "SELECT project, pr, issue, state, merged_at, title, created_at, reviews, blockers FROM pr_outcomes ORDER BY project, pr"
    for project, n, issue, state, merged, title, created, reviews, blockers in conn.execute(q):
        if repo_project and project != repo_project:
            continue
        if args.project and I.base_project(args.project) != project:
            continue
        try:
            bl = json.loads(blockers) if blockers else []
        except ValueError:
            bl = []
        out[project].append({"n": n, "issue": issue, "state": state.upper(), "merged": merged, "title": title or "",
                             "created": created or "", "reviews": reviews or 0, "blockers": bl, "has_reviews": reviews is not None})
    return out


def build(conn, args, I):
    """(filas por PR, efecto de las lecciones, cobertura)."""
    # --repo se resuelve a un proyecto con la misma función que compare (error de uso si choca con --project, o si es ambiguo)
    repo_project = I.resolve_repo_project(conn, args) if args.repo else None
    in_repo = lambda project: repo_project is None or I.base_project(project) == repo_project   # noqa: E731
    entries = [x for x in load_entries(conn, args, I) if in_repo(x["project"])]
    events = M.load_events()
    prs_of = load_prs(conn, args, I, repo_project)
    contract = contract_events(events, in_repo)
    by_project = defaultdict(list)
    no_pr, unattributed = [], []
    for x in entries:
        if not x["attributed"]:
            unattributed.append(x)
        elif I.base_project(x["project"]) in prs_of:
            by_project[I.base_project(x["project"])].append(x)
        else:
            no_pr.append(x)
    rows, in_rows, merged_without = [], [], 0
    first = conn.execute("SELECT MIN(occurred_at) FROM usage_events").fetchone()[0]
    lo = max(filter(None, [first, args.since and I.local_start(args.since)]), default=None)
    hi = args.until and I.local_start(args.until + timedelta(days=1))
    for project, prs in prs_of.items():
        xs = by_project.get(project, [])
        by_n = {p["n"]: p for p in prs}
        members = defaultdict(list)         # la unidad (issue con todos sus PRs, o el PR solo) -> sus PRs
        for p in prs:
            members[I.pr_unit_key(project, p["issue"], p["n"])].append(p)
        unit_of = {p["n"]: anchor(members[I.pr_unit_key(project, p["issue"], p["n"])])["n"] for p in prs}   # PR -> el PR de su fila
        group = defaultdict(list)
        for p in prs:
            group[unit_of[p["n"]]].append(p)
        mapped = defaultdict(list)
        for x in xs:
            u = None
            if x["pr"] in by_n:
                u = unit_of[x["pr"]]
            elif x["issue"] is not None and (project, "issue", x["issue"]) in members:
                u = unit_of[anchor(members[(project, "issue", x["issue"])])["n"]]
            if u is None:
                no_pr.append(x)
            else:
                mapped[u].append(x)
        for u, ss in mapped.items():
            ps, a = group[u], by_n[u]
            sids = {x["sid"] for x in ss if x["sid"]}
            ev = [e for sid in sids for e in events.get(sid[:8], []) if not e.get("type", "").startswith("contract_")]
            issues = {p["issue"] for p in ps if p["issue"] is not None} | {x[k] for x in ss for k in ("issue", "pr") if x[k] is not None}
            ev += [e for i in issues for e in contract.get((project, i), [])]
            closed = {p["n"] for p in ps if p["state"] == "CLOSED"}
            review = [x for x in ss if x["role"] == "review"]
            starts = [x["start"] for x in ss if x["start"]]
            cost = money
            rows.append({
                "repo": project, "pr": u, "prs": sorted(p["n"] for p in ps), "issue": a["issue"],
                "title": a["title"], "state": a["state"], "start": min(starts) if starts else a["created"], "merged": a["merged"],
                "cost": cost(ss), "cost_review": cost(review), "cost_impl": cost([x for x in ss if x["role"] != "review"]),
                "tokens": sum(x["t"].tokens for x in ss), "unpriced_tokens": sum(x["t"].unpriced for x in ss),
                "reviews": sum(p["reviews"] for p in ps),
                "rev_sessions": len({x["sid"] for x in review}),
                "impl_sessions": len({x["sid"] for x in ss if x["role"] != "review"}),
                "deviations": len(ev),
                # bloq = TOTAL de bloqueantes de todas las reviews publicadas en GitHub de los PRs del issue (la misma fuente
                # que «en GH»): uno que sigue abierto y se repite en la ronda siguiente cuenta de nuevo, porque costó otra ronda
                "blockers": sum(b or 0 for p in ps for b in p["blockers"]),
                "blockers_unparsed": sum(1 for p in ps for b in p["blockers"] if b is None),
                "reviews_unknown": sum(1 for p in ps if not p["has_reviews"]),   # PRs guardados antes de la migración 7: sin reviews hasta el próximo --refresh
                "rework_prs": len(closed), "rework_cost": cost([x for x in ss if x["pr"] in closed]),
            })
            in_rows.extend(ss)
        # solo los mergeados dentro de lo que el store cubre: desde su primer evento y dentro de --since/--until
        merged_without += sum(1 for u in {unit_of[p["n"]] for p in prs if p["merged"]} - set(mapped)
                              if (not lo or by_n[u]["merged"] >= lo) and (not hi or by_n[u]["merged"] < hi))
    rows.sort(key=lambda r: r["start"])

    def part(xs_):
        return {"tokens": sum(x["t"].tokens for x in xs_), "cost_usd": round(sum(x["t"].cost for x in xs_), 2)}
    total = sum(x["t"].tokens for x in entries)
    attributed = sum(x["t"].tokens for x in in_rows)
    coverage = {"total_tokens": total, "attributed_tokens": attributed,
                "attributed_pct": round(100 * attributed / total, 1) if total else None,
                "unattributed": part(unattributed), "no_pr": part(no_pr),
                "unpriced_tokens": sum(x["t"].unpriced for x in entries), "merged_without_consumption": merged_without}
    return rows, M.lessons_effect(rows, M.load_lessons()), coverage


def accepted(rows):
    """n de PRs mergeados y, con n ≥ 20, p50 y p90 de costo y de tokens."""
    merged = [r for r in rows if r["state"] == "MERGED"]
    out = {"n": len(merged)}
    if len(merged) >= MIN_N:
        known = [r["cost"] for r in merged if r["cost"] is not None]   # los PRs sin tarifa no entran al percentil del costo
        if len(known) < len(merged):
            out["cost_excluded"] = len(merged) - len(known)
        for p in (50, 90):
            if known:
                out[f"p{p}_cost"] = round(percentile(known, p), 2)
            out[f"p{p}_tokens"] = percentile([r["tokens"] for r in merged], p)
    return out


def show(rows, acc, cov, I):
    M_, B, R = "\033[2m", "\033[1m", "\033[0m"
    if not rows:
        print("sin PRs con sesiones de agente")
    else:
        usd0 = lambda c: "N/D" if c is None else "$" + format(c, ",.2f")   # noqa: E731
        print(f"{B}{'repo':<20}{'PR':>5}  {'estado':<7}{'costo':>9}{'impl $':>9}{'review $':>10}{'rondas':>8}{'en GH':>7}{'impl':>6}{'desv':>6}{'bloq':>6}  título{R}")
        for r in rows:
            st = {"MERGED": "merged", "OPEN": "abierto", "CLOSED": "cerrado"}.get(r["state"], r["state"])
            print(f"{r['repo'][:19]:<20}{r['pr']:>5}  {st:<7}{usd0(r['cost']):>9}"
                  f"{usd0(r['cost_impl']):>9}{usd0(r['cost_review']):>10}"
                  f"{max(r['reviews'], r['rev_sessions']):>8}{r['reviews']:>7}{r['impl_sessions']:>6}{r['deviations']:>6}{r['blockers']:>6}"
                  f"  {M_}{r['title'][:40]}{R}" + (f" {M_}(+{len(r['prs']) - 1} PRs del issue, {r['rework_prs']} sin merge){R}" if len(r["prs"]) > 1 else ""))
        known = [r for r in rows if r["cost"] is not None]
        tot = sum(r["cost"] for r in known)
        print(f"{M_}{len(rows)} PRs · ${tot:,.2f}" + (f" ({len(rows) - len(known)} sin tarifa: N/D)" if len(known) < len(rows) else "")
              + f" · promedio ${tot / max(1, len(known)):,.2f} por PR · "
              f"rondas = máx(reviews en GitHub, sesiones /review-pr) · bloq = bloqueantes sumados de todas las reviews en GitHub{R}")
        ti, tr = sum(r["cost_impl"] or 0 for r in rows), sum(r["cost_review"] or 0 for r in rows)
        if tot:
            print(f"{M_}por rol: implementer ${ti:,.2f} ({ti / tot:.0%}) · reviewer ${tr:,.2f} ({tr / tot:.0%}) · "
                  f"review por ronda ${tr / max(1, sum(max(r['reviews'], r['rev_sessions']) for r in rows)):,.2f}{R}")
        # Si una regla funciona lo mide bk learn effect (por regla y por clase de hallazgo, ADR-006); acá queda
        # costo y rondas por PR, así hay una sola respuesta para cada pregunta.
        print(f"{M_}¿las reglas bajan sus hallazgos? → bk learn effect{R}")
    line = f"mergeados: n {acc['n']}"
    if "p50_tokens" in acc:
        excl = f" (sin {acc['cost_excluded']} PRs sin tarifa)" if "cost_excluded" in acc else ""
        line += (f" · costo ≈ API p50 {I.usd(acc.get('p50_cost'))} · p90 {I.usd(acc.get('p90_cost'))}{excl}"
                 f" · tokens p50 {I.n(acc['p50_tokens'])} · p90 {I.n(acc['p90_tokens'])}")
    print(line)
    pct = "—" if cov["attributed_pct"] is None else f"{cov['attributed_pct']:.1f} %".replace(".", ",")
    print(f"cobertura: {pct} de los tokens ({I.n(cov['attributed_tokens'])} de {I.n(cov['total_tokens'])}) están en un PR · "
          f"sin atribuir {I.n(cov['unattributed']['tokens'])} ({I.usd(cov['unattributed']['cost_usd'])}) · "
          f"atribuido sin PR {I.n(cov['no_pr']['tokens'])} ({I.usd(cov['no_pr']['cost_usd'])}) · "
          f"issues mergeados sin consumo atribuido (una fila por issue) {cov['merged_without_consumption']}")
    if cov["unpriced_tokens"]:
        print(f"sin tarifa (N/D, no suman al costo): {I.n(cov['unpriced_tokens'])} tokens")


def run(conn, args, I):
    rows, effect, cov = build(conn, args, I)
    hint = I.sample_hint(conn, args) if not rows else None
    if hint:
        print(f"bk insights: {hint}", file=sys.stderr)
    stale = sum(r["reviews_unknown"] for r in rows)
    if stale:
        print(f"bk insights: {stale} PRs se guardaron sin sus reviews (antes de la migración 7): corré efficiency --refresh para traerlas", file=sys.stderr)
    acc = accepted(rows)
    if args.json:
        json.dump({"unit": "pr", "filters": I.filters_of(args), "prs": rows, "lessons": effect, "accepted": acc,
                   "coverage": cov}, sys.stdout, ensure_ascii=False, indent=1)
        print()
        return 0
    show(rows, acc, cov, I)
    return 0
