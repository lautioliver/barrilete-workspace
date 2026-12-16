// alt+k: todo lo que se puede hacer, por nombre y con su tecla. Lo del kit primero (lanzar, revisar, aprobar),
// después chats, vistas y la ventana. Las entradas de `bk palette` que no tienen panel propio llegan de
// `bk _hub palette` (lib/palette.py es la lista única) y se corren según su tipo: run lanza, show muestra la
// salida, view abre la pantalla en una terminal sobre la ventana.

import { div } from "gpui-kit";
import { h_flex } from "gpui-base";
import { run, openOverlay, focused, notify } from "herdr";
import { Panel, rank, bk, bin, launch, goto, termPopup, chips, keyOf, lit, cwd, lastLine } from "./kit.js";

const view = (name) => (p) => goto(`bk-${name}`);
const CERRAR = { kind: "dialog", width: 540, height: 400 };   // el SIZE de herdr/mods/cerrar
// Todos los chats y terminales abiertos, para marcar varios y cerrarlos juntos (herdr/mods/cerrar con many)
const cerrarVarios = () => goto("bk-cerrar", { props: { many: true }, overlay: CERRAR });
const bitacora = (topic) => {
  const to = focused()?.terminal;
  bk(["bitacora", ...(to ? ["--to", to] : []), ...(topic ? [topic] : [])]).then((r) => notify(r.code === 0
    ? { title: "Bitácora", body: lastLine(r.stdout).replace(/\x1b\[[0-9;]*m/g, "").replace(/^→ /, ""), level: "success", timeout: 5000 }
    : { title: "No pude pedir la bitácora", body: lastLine(r.stderr || r.stdout).replace(/^bk: /, ""), level: "error" }));
};
const herdr = (name, args) => (p) => { p.close(); run(name, args); };
const out = (title, args) => (p) => goto("bk-out", { props: { title, args, dir: cwd() } });

// Las cuentas (bk account), sin tipear el comando: pide el nombre y hace el login en una terminal sobre la ventana.
// El nombre se valida como en lib/accounts.py antes de llegar al shell; uno que no sirve vuelve a preguntar.
const NOMBRE = /^[a-z0-9][a-z0-9-]{0,30}$/;
const cuenta = ({ title, help, verb, ok = (n) => n !== "default" && NOMBRE.test(n), cmd }) => {
  const ask = (p, error) => p.askFor({ label: "cuenta", title, help: error ?? help, verb, run: (text) => {
    if (!ok(text)) return ask(p, `«${text}» no sirve: minúsculas, números y guiones, empezando con letra o número.`);
    termPopup(p, "account", `'${bin()}' ${cmd(text)}`, cwd(), [0.7, 0.6]);
  } });
  return (p) => ask(p);
};
const nuevaCuenta = (prov, Prov) => cuenta({ title: `Nombre de la cuenta nueva de ${Prov}`, verb: "crear e iniciar sesión",
  help: `Minúsculas, números y guiones (p. ej. trabajo). Después se abre el login de ${Prov}; las conversaciones son las mismas de siempre.`,
  cmd: (n) => `account new ${prov} ${n}` });

// [id, grupo, título, comando que se ve a la derecha, tecla (acción de keys.json) | null, palabras, acción]
const NATIVE = [
  ["issues", "Agentes", "Implementar un issue…", "bk run", "mod.open:bk-issues", "lanzar implementer agente", view("issues")],
  ["prs", "Agentes", "Revisar o corregir un PR…", "bk review · bk fix", "mod.open:bk-prs", "reviewer pull request", view("prs")],
  ["plan", "Agentes", "Planear una feature", "bk plan", null, "planner idea", (p) => p.askFor({ label: "plan", title: "¿Qué querés planear?", help: "El planner corre /plan-feature en la raíz del proyecto.", verb: "lanzar el planner", run: (text) => { p.close(); launch("Planner", ["plan", text]); } })],
  ["orchestrate", "Agentes", "Orquestar (hasta 3 issues)", "bk orchestrate", null, "orchestrator repartir", (p) => { p.close(); launch("Orquestador", ["orchestrate"]); }],
  ["tasks", "Agentes", "Tareas y aprobaciones", "bk tasks · bk approve", "mod.open:bk-tasks", "te esperan checkpoints aprobar reviewer", view("tasks")],
  ["todo", "Agentes", "TODO del panel derecho: los pasos del issue de este chat", "bk _todo", "mod.open:bk-todo", "pasos casillas hecho cuando checklist tareas issue", view("todo")],
  ["agents", "Agentes", "Agentes: ver, escribirles, cerrar", "bk ls · say · stop", "mod.open:bk-agents", "peek watch lista", view("agents")],
  ["profiles", "Agentes", "Perfiles de modelos y tareas…", "bk profile · bk ask", null, "perfil modelos proveedor codex claude gemini editar nuevo tarea imagenes investigar", view("profiles")],
  ["cuentas", "Sesión", "Cuentas: cambiar de cuenta con un clic…", "bk account", null, "cuenta mail correo login sesion claude codex cambiar usar", view("cuentas")],
  ["next", "Agentes", "Ir al que te espera", "bk go", "mod.open:bk-next", "saltar bloqueado terminó", view("next")],
  ["chat", "Chats", "Chat nuevo en este proyecto", "bk chat", "mod.open:bk-chat", "claude otro", view("chat")],
  // /bitacora <tema> al chat que mirás (o al del espacio): bk bitacora decide a cuál y avisa si no pudo
  ["bitacora", "Sesión", "Bitácora: guardar lo de este chat…", "bk bitacora", null, "bitacora tema guardar registro docs", (p) => p.askFor({
    label: "bitacora", title: "¿Sobre qué tema?", help: "Le pide /bitacora <tema> al chat que mirás (o al del espacio). Vacío: el chat propone uno.",
    verb: "pedirla", optional: true,
    run: (text) => { p.close(); bitacora(text); } })],
  ["new", "Chats", "Nuevo… (rama, suelto, otro proyecto)", "bk new", "mod.open:bk-new", "workspace abrir proyecto worktree", view("new")],
  ["sessions", "Chats", "Sesiones: saltar o retomar", "bk s", "mod.open:bk-sessions", "resume recientes orca", view("sessions")],
  ["close-many", "Chats", "Cerrar varios chats y terminales…", "", null, "cerrar limpiar borrar sesiones terminales varios muchos abiertos viejos", cerrarVarios],
  ["account-claude", "Sesión", "Agregar una cuenta de Claude…", "bk account new claude", null, "cuenta login anthropic usuario mail nueva sumar", nuevaCuenta("claude", "Claude")],
  ["account-codex", "Sesión", "Agregar una cuenta de Codex…", "bk account new codex", null, "cuenta login openai chatgpt usuario nueva sumar", nuevaCuenta("codex", "Codex")],
  ["account-login", "Sesión", "Volver a iniciar sesión en una cuenta…", "bk account login", null, "cuenta login sesión vencida credenciales",
    cuenta({ title: "¿En qué cuenta?", verb: "iniciar sesión", ok: (n) => NOMBRE.test(n),
      help: "Su nombre, como lo muestra «Cuentas de Claude y Codex» (default: la de siempre de Claude).", cmd: (n) => `account login ${n}` })],
  ["handoff", "Chats", "Pedir el resumen y seguir en un chat nuevo", "bk handoff", "mod.open:bk-handoff", "contexto clear", view("handoff")],
  ["context", "Chats", "Umbral de contexto: con cuánto seguir en un chat nuevo…", "bk context", "mod.open:bk-handoff", "contexto ventana tokens umbral límite 200k handoff resumen",
    // alt+h ya parado en el umbral en uso; la forma del popup es la de "handoff" en views.json
    (p) => goto("bk-handoff", { props: { section: "limit" }, overlay: { kind: "popup", at: "top", offset: 64, width: 640, height: 0.7 } })],
  ["back", "Chats", "Volver al chat de este espacio", "", "mod.open:bk-back", "orquestador", view("back")],
  ["last", "Chats", "Volver a donde estabas", "", "mod.open:bk-last", "anterior atrás", view("last")],
  ["changes", "Ver", "Cambios del panel derecho: lo sin commitear y su diff", "bk changes", "mod.open:bk-cambios", "diff git", herdr("mod.open", { name: "bk-cambios" })],
  ["branches", "Ver", "Ramas de todos los proyectos", "", "mod.open:bk-branches", "ramas branch worktree limpiar borrar", view("branches")],
  ["stats", "Ver", "Insights", "bk insights · tokens y costo", "mod.open:bk-stats", "insights estadísticas tokens costo modelos roles sesiones", view("stats")],
  ["term", "Ver", "Terminal rápida", "bk term", "mod.open:bk-term", "shell", view("term")],
  ["ayuda", "Ver", "Piola: el ayudante del workspace (Codex)", "", "mod.open:bk-ayuda", "piola ayudante ayuda codex problema no anda arreglar soporte", view("ayuda")],
  ["keys", "Ver", "Teclas", "", "mod.open:bk-keys", "atajos ayuda shortcuts", view("keys")],
  ["music", "Ver", "Radio", "bk song", "mod.open:bk-song", "música song", view("song")],
  ["look", "Ventana", "Aspecto: tema, fuente y paneles", "", "mod.open:bk-look", "customize colores theme", view("look")],
  ["split-r", "Ventana", "Dividir a la derecha", "", "pane.split:right", "pane split", herdr("pane.split", { direction: "right" })],
  ["split-d", "Ventana", "Dividir abajo", "", "pane.split:down", "pane split", herdr("pane.split", { direction: "down" })],
  ["zoom", "Ventana", "Agrandar este pane", "", "pane.zoom", "zoom maximizar", herdr("pane.zoom")],
  ["sidebar", "Ventana", "Mostrar u ocultar la barra", "", "layout.toggle:sidebar", "sidebar izquierda", herdr("layout.toggle", { id: "sidebar" })],
  ["lado", "Ventana", "Mostrar u ocultar el panel derecho", "", "layout.toggle:lado", "github estado", herdr("layout.toggle", { id: "lado" })],
  ["tab-close", "Ventana", "Cerrar esta pestaña", "", "tab.close", "cerrar", herdr("tab.close")],
  ["tab-rename", "Ventana", "Renombrar esta pestaña", "", "tab.rename", "nombre", herdr("tab.rename")],
  ["picker", "Ventana", "Ir a un espacio o pestaña…", "", "mod.open:picker", "saltar buscar", herdr("mod.open", { name: "picker" })],
  ["herdr", "Ventana", "Comandos de Herdr", "", "app.palette", "paleta app", herdr("app.palette")],
  ["settings", "Ventana", "Ajustes de Herdr", "", "app.settings", "preferencias", herdr("app.settings")],
];

// Comandos de lib/palette.py que ya tienen entrada nativa arriba (no se repiten)
const COVERED = /^(run|review|fix|plan|orchestrate|stop|watch|changes|term|s|stats|customize|peek|ls|handoff|context|chat|song|profile|ask|models|bitacora)\b/;
// Lo que en Herdr no va: el tema y la fuente de Ghostty (los de Herdr están en «Aspecto»), y elegir la cuenta
// escribiendo su nombre (cada cuenta tiene su fila, accountEntries)
const NOT_HERE = /^(theme|font)\b|^account use$/;
const GROUPS = ["Recientes", "Perfil", "Agentes", "Chats", "Ver", "GitHub", "Sesión", "Barra", "Facultad", "Música", "Ventana"];

export default class Palette extends Panel {
  setup() {
    this.title = "Comandos";
    this.placeholder = "¿Qué querés hacer?";
    this.extra = [];
    this.recent = JSON.parse(localStorage.getItem("recent") ?? "[]");
  }

  async load() {
    const d = await bk(["_hub", "palette"], { json: true, timeout: 8000 });
    this.profiles = d.profile ?? { active: null, profiles: [] };
    this.accounts = d.accounts ?? { space: "", using: {}, list: [] };
    this.extra = (d.items ?? []).filter((e) => !COVERED.test(e.cmd) && !NOT_HERE.test(e.cmd)).map((e) => ({
      id: `bk:${e.cmd}`, group: GROUPS.includes(e.group) ? e.group : "Sesión", title: e.label, hint: `bk ${e.cmd}`, key: null, words: e.cmd,
      go: (p) => this.generic(p, e),
    }));
  }

  generic(p, e) {
    const args = e.cmd.split(" ");
    const go = (extra) => {
      const all = [...args, ...extra];
      if (e.kind === "show") return goto("bk-out", { props: { title: e.label, args: all, dir: cwd() } });
      if (e.kind === "view") return termPopup(p, args[0], `'${bin()}' ${all.join(" ")}`, cwd());
      p.close();
      launch(e.label, all);
    };
    if (e.arg) return p.askFor({ label: args[0], title: e.label, help: `Falta: ${e.arg}`, run: (text) => go(text.split(/\s+/)) });
    go([]);
  }

  entries() {
    const native = NATIVE.map(([id, group, title, hint, action, words, go]) => ({ id, group, title, hint, key: action ? keyOf(action) : null, words, go }));
    return [...native, ...this.profileEntries(), ...this.accountEntries(), ...this.extra];
  }

  // Un renglón por cuenta (bk account use, por espacio): la de siempre y las de bk account de cada proveedor que
  // tenga alguna. Enter la elige para el espacio de acá; la que usa, marcada. El chat abierto sigue con la que
  // tenía hasta relanzarlo («Usar otra cuenta y relanzar el chat»).
  accountEntries() {
    const { space, using = {}, list = [] } = this.accounts ?? {};
    const PROV = { claude: "Claude", codex: "Codex" };
    return Object.keys(PROV).filter((prov) => list.some((a) => a.provider === prov)).flatMap((prov) =>
      ["default", ...list.filter((a) => a.provider === prov).map((a) => a.name)].map((name) => {
        const shown = name === "default" ? "la de siempre" : name, on = (using[prov] ?? "default") === name;
        return {
          id: `account:${prov}:${name}`, group: "Sesión", key: null, hint: `bk account use ${name}${name === "default" ? ` ${prov}` : ""}`,
          title: on ? `Cuenta de ${PROV[prov]}: ${shown} · en uso${space ? ` en ${space}` : ""}` : `Usar la cuenta de ${PROV[prov]} ${shown}${space ? ` en ${space}` : ""}`,
          words: `cuenta usar cambiar ${prov} ${name} ${shown}`,
          go: out(`Cuenta de ${PROV[prov]}`, ["account", "use", name, ...(name === "default" ? [prov] : [])]),
        };
      }));
  }

  // Un renglón por perfil de modelos (bk profile): escribir «barato» y enter lo cambia. El activo, marcado.
  profileEntries() {
    const { active, profiles = [] } = this.profiles ?? {};
    // A la derecha solo los modelos, sin repetir: el detalle por rol está en el panel de edición
    return profiles.map(({ name, summary, models }) => ({
      id: `profile:${name}`, group: "Perfil", title: name === active ? `Perfil ${name} · activo` : `Usar el perfil ${name}`,
      hint: models ?? summary, key: null, words: `perfil modelos ${name} ${summary}`,
      go: (p) => {
        p.close();
        if (name === active) return goto("bk-profiles");
        bk(["profile", name]).then((r) => notify(r.code === 0
          ? { title: `Perfil ${name}`, body: lastLine(r.stdout).replace(/^perfil [^:]*: /, ""), level: "success", timeout: 5000 }
          : { title: `No pude usar el perfil ${name}`, body: lastLine(r.stderr), level: "error" }));
      },
    }));
  }

  rows() {
    const all = this.entries();
    if (!this.query.trim()) {
      const recent = this.recent.map((id) => all.find((e) => e.id === id)).filter(Boolean).slice(0, 4);
      const rows = [];
      if (recent.length) rows.push({ head: "Recientes" }, ...recent.map((e) => ({ key: `r-${e.id}`, e })));
      for (const g of GROUPS.slice(1)) {
        const members = all.filter((e) => e.group === g);
        if (members.length) rows.push({ head: g }, ...members.map((e) => ({ key: e.id, e })));
      }
      return rows;
    }
    return rank(all, this.query, (e) => [e.title, `${e.group} ${e.hint} ${e.words}`]).map(({ item, hits }) => ({ key: item.id, e: item, hits }));
  }

  draw(t, r, on) {
    return h_flex().flex_1().min_w(0).gap(10).items_center()
      .child(div().flex_1().min_w(0).child(lit(t, r.e.title, r.hits, on ? t.foreground : t.muted)))
      .when(Boolean(r.e.hint), (el) => el.child(div().flex_none().max_w(240).truncate().text_size(11.5).text_color(t.dim).child(r.e.hint)))
      .when(Boolean(r.e.key), (el) => el.child(chips(t, r.e.key ?? "", on)));
  }

  hints() { return [["enter", "hacer"], ["up", ""], ["down", "elegir"], ["escape", "cerrar"]]; }

  enter(r) {
    const e = r.e;
    this.recent = [e.id, ...this.recent.filter((x) => x !== e.id)].slice(0, 12);
    localStorage.setItem("recent", JSON.stringify(this.recent));
    e.go(this);
  }
}
