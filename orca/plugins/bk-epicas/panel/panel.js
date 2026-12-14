// Panel Épicas: pide las épicas al worker (epicas.list) y las dibuja. Cada sub-issue es hecho, con agente (un
// workspace de Orca trabaja en él), libre (abierto y sin bloqueos abiertos) o bloqueado, como la sección ÉPICAS
// de Herdr (herdr/mods/agentes). Un libre se lanza con bk run N, después de confirmar.
const orca = window.orca
const $ = (id) => document.getElementById(id)
const el = (tag, cls, text) => {
  const n = document.createElement(tag)
  if (cls) n.className = cls
  if (text != null) n.textContent = text
  return n
}
const ekey = (x) => `${x.repo}#${x.number}`
const short = (repo) => String(repo).split('/').pop()
const MARK = { done: '✓', work: '●', free: '○', wait: '⧗' }
const STATE = { working: 'trabajando', permission: 'pide permiso', done: 'terminó', active: 'abierto', inactive: 'quieto' }

let data = null
let confirming = null // ekey del libre que espera el segundo clic
const errors = new Map() // ekey → error de su último lanzamiento
const OPEN_KEY = 'epicas.abiertas'
const opened = new Set(JSON.parse(localStorage.getItem(OPEN_KEY) || '[]'))

function rows(e) {
  const agentOf = new Map()
  for (const c of e.chats) if (c.issue && c.repo && !agentOf.has(`${c.repo}#${c.issue}`)) agentOf.set(`${c.repo}#${c.issue}`, c)
  return (e.subs ?? []).map((s) => {
    const open = s.state === 'open'
    const agent = open ? agentOf.get(ekey(s)) ?? null : null
    const blocked_by = open ? s.blocked_by ?? [] : []
    return { ...s, blocked_by, agent, kind: !open ? 'done' : agent ? 'work' : blocked_by.length ? 'wait' : 'free' }
  })
}

function github(x) {
  return () => orca.shell?.openExternal(`https://github.com/${x.repo}/issues/${x.number}`).catch(() => {})
}

function subRow(e, r, cross) {
  const li = el('li', `sub ${r.kind}`)
  li.append(el('span', 'mark', MARK[r.kind]))
  const num = el('span', 'num', cross ? `${short(r.repo)}#${r.number}` : `#${r.number}`)
  num.title = 'Abrir en GitHub'
  num.onclick = github(r)
  li.append(num, el('span', 't', r.title))
  li.querySelector('.t').title = r.title
  const more = el('div', 'more')
  const k = ekey(r)
  if (r.kind === 'work') {
    const a = el('a', 'chat', r.agent.name)
    a.title = 'Mostrar ese workspace'
    a.onclick = () => orca.plugin.request('epicas.open', { workspaceId: r.agent.workspaceId }).catch(fail)
    more.append(a)
    if (r.agent.state) more.append(el('span', null, STATE[r.agent.state] ?? r.agent.state))
  } else if (r.kind === 'wait') {
    more.append(el('span', null, `espera ${r.blocked_by.map((b) => (b.repo === r.repo ? `#${b.number}` : `${short(b.repo)}#${b.number}`)).join(', ')}`))
  } else if (r.kind === 'free') {
    const why = e.nolaunch?.[r.repo]
    const where = e.launchIn?.[r.repo]
    if (why) {
      const s = el('span', 'err', 'no se puede lanzar')
      s.title = why
      more.append(s)
    } else if (!where?.workspaceId) {
      more.append(el('span', 'err', where ? `${where.dir} no está en Orca` : 'sin carpeta para lanzar'))
    } else if (confirming === k) {
      more.append(el('span', null, `bk run ${r.number} en ${where.name}`))
      const yes = el('button', 'go', 'Lanzar')
      yes.onclick = () => launch(r)
      const no = el('button', null, 'Cancelar')
      no.onclick = () => { confirming = null; draw() }
      more.append(yes, no)
    } else {
      const b = el('button', null, 'Lanzar…')
      b.onclick = () => { confirming = k; errors.delete(k); draw() }
      more.append(b)
    }
  }
  if (errors.has(k)) more.append(el('span', 'err', errors.get(k)))
  if (more.childNodes.length) li.append(more)
  return li
}

function epicCard(e) {
  const rs = rows(e)
  const cross = rs.some((r) => r.repo !== e.repo)
  const card = el('details', 'epic')
  card.open = opened.has(e.key) || (!opened.size && e.done < e.total)
  card.ontoggle = () => {
    card.open ? opened.add(e.key) : opened.delete(e.key)
    localStorage.setItem(OPEN_KEY, JSON.stringify([...opened]))
  }
  const sum = el('summary')
  const top = el('div', 'top')
  const num = el('span', 'num dim', `${short(e.repo)}#${e.number}`)
  num.title = 'Abrir en GitHub'
  num.onclick = (ev) => { ev.preventDefault(); github(e)() }
  const title = el('span', 'title', e.title)
  title.title = e.title
  const count = { work: 0, free: 0, wait: 0 }
  for (const r of rs) if (r.kind in count) count[r.kind]++
  const tail = rs.length ? [`${e.done}/${e.total}`, count.work && `${count.work} con agente`, count.free && `${count.free} libre${count.free > 1 ? 's' : ''}`].filter(Boolean).join(' · ') : `${e.done}/${e.total}`
  top.append(title)
  const meta = el('div', 'meta dim')
  meta.append(num, el('span', null, ` · ${tail}`))
  const bar = el('div', 'bar')
  const order = ['done', 'work', 'free', 'wait']
  const sorted = rs.length ? [...rs].sort((a, b) => order.indexOf(a.kind) - order.indexOf(b.kind)) : Array.from({ length: e.total }, (_, i) => ({ kind: i < e.done ? 'done' : 'wait' }))
  for (const r of sorted) bar.append(el('i', r.kind))
  sum.append(top, meta, bar)
  card.append(sum)
  const ul = el('ul', 'subs')
  if (!rs.length) ul.append(el('li', 'dim', 'bk todavía no trajo los sub-issues'))
  const byKind = [...rs].sort((a, b) => order.indexOf(a.kind) - order.indexOf(b.kind) || a.number - b.number)
  for (const r of byKind) ul.append(subRow(e, r, cross))
  card.append(ul)
  return card
}

function draw() {
  const list = $('list')
  list.replaceChildren()
  if (!data) return
  const when = new Date(data.at)
  $('when').textContent = `${data.stale ? 'guardado ' : ''}${when.toLocaleTimeString('es', { hour: '2-digit', minute: '2-digit' })}${data.offline ? ' · sin red' : ''}`
  if (!data.epics.length) {
    $('status').textContent = 'Ningún workspace de Orca tiene un issue con épica.'
    return
  }
  $('status').textContent = ''
  for (const e of data.epics) list.append(epicCard(e))
}

function fail(err) {
  $('status').className = 'err'
  $('status').textContent = err?.message || String(err)
}

async function load(force) {
  $('refresh').disabled = true
  if (!data) { $('status').className = 'dim'; $('status').textContent = 'Preguntándole a bk…' }
  try {
    data = await orca.plugin.request('epicas.list', { force }, { timeoutMs: 120000 })
    $('status').className = 'dim'
    draw()
  } catch (err) {
    fail(err)
  } finally {
    $('refresh').disabled = false
  }
}

async function launch(r) {
  confirming = null
  const k = ekey(r)
  try {
    const res = await orca.plugin.request('epicas.launch', { repo: r.repo, number: r.number }, { timeoutMs: 30000 })
    if (!res.ok) errors.set(k, res.error)
  } catch (err) {
    errors.set(k, err?.message || String(err))
  }
  draw()
  if (!errors.has(k)) setTimeout(() => load(true), 5000) // que aparezca su workspace
}

orca.plugin.on('epicas.changed', (res) => { data = res; draw() })
orca.on('workspace.created', () => load(true))
orca.on('workspace.removed', () => load(true))
$('refresh').onclick = () => load(true)
setInterval(() => load(false), 5 * 60 * 1000)
load(false)
