// Worker del panel Épicas: un proceso Node aparte (perfil trusted-worker).
// epicas.list  → las épicas de los workspaces locales de Orca, agrupadas, con bk _epica --json (lib/herdr_epica.py).
//   Orca no pone el número del issue en la carpeta ni en la rama de sus workspaces: a bk le van, de cada uno, su issue
//   vinculado (linkedIssue de `orca worktree list`, como #N) y la sesión de Claude de cada agente (agents.list), con
//   la que bk lee la conversación (el chat del checkout principal que implementa en <repo>-wt/N).
// epicas.launch → bk run N en una terminal nueva del workspace de la carpeta donde bk lo lanza (dirs de bk _epica)
// epicas.open  → muestra un workspace (el chat que trabaja en un sub-issue)
import { execFile } from 'node:child_process'
import { realpathSync } from 'node:fs'
import { homedir } from 'node:os'

const HOME = homedir()
const PATH = [`${HOME}/.local/bin`, '/opt/homebrew/bin', '/usr/local/bin', '/Applications/Orca.app/Contents/Resources/bin', process.env.PATH || '/usr/bin:/bin'].join(':')
const TTL = 60_000 // bk _epica guarda lo de GitHub 5 min; esto solo evita relanzarlo en cada apertura del panel

function run(bin, args, timeout) {
  return new Promise((resolve, reject) => {
    execFile(bin, args, { env: { ...process.env, PATH }, timeout, maxBuffer: 16 << 20 }, (err, stdout, stderr) => {
      if (err) reject(new Error(String(stderr || err.message).trim().split('\n').filter(Boolean).pop() || `bk salió con ${err.code}`))
      else resolve(String(stdout))
    })
  })
}
const bk = (args, timeout) => run('bk', args, timeout)

// carpeta real → número del issue vinculado en Orca; sin el CLI de Orca, ninguno (queda lo de la rama y la carpeta)
export async function linkedIssues() {
  try {
    const { result } = JSON.parse(await run('orca', ['worktree', 'list', '--json'], 30_000))
    const out = new Map()
    for (const w of result?.worktrees ?? []) {
      const n = w.linkedIssue ?? w.linkedItems?.find((i) => i?.provider === 'github' && i?.type === 'issue')?.number
      if (Number.isInteger(n) && n > 0 && w.path) out.set(real(w.path), n)
    }
    return out
  } catch {
    return new Map()
  }
}

// los agentes de un workspace con sesión (sin permiso agent:read o sin agentes, ninguno)
async function agentsOf(orca, w) {
  if (!w.status?.terminalCount) return []
  try {
    const { agents } = await orca.host.call('agents.list', { workspaceId: w.id })
    return (agents ?? []).filter((a) => typeof a.sessionId === 'string' && /^[\w-]+$/.test(a.sessionId))
  } catch {
    return []
  }
}

const real = (p) => { try { return realpathSync(p) } catch { return p } }
const isLocal = (w) => (w.hostId === 'local' || w.hostId == null) && !/^(\\\\wsl|\/\/wsl)/i.test(w.path)
const branchOf = (w) => String(w.branch ?? '').replace(/^refs\/heads\//, '')

export async function collect(orca) {
  const { workspaces } = await orca.host.call('workspace.list', { includeStatus: true })
  const ws = workspaces.filter(isLocal)
  const [linked, agents] = await Promise.all([linkedIssues(), Promise.all(ws.map((w) => agentsOf(orca, w)))])
  // una consulta por agente con sesión (cada chat puede estar en otro issue), o una por workspace si no tiene
  const rows = ws.flatMap((w, i) => {
    const n = linked.get(real(w.path))
    const q = [w.path, branchOf(w), n ? `#${n}` : '', '']
    return agents[i].length ? agents[i].map((a) => ({ w, title: a.title, q: [...q, a.sessionId] })) : [{ w, title: null, q }]
  })
  const out = rows.length ? JSON.parse(await bk(['_epica', '--json', JSON.stringify(rows.map((r) => r.q))], 300_000)) : []
  const epics = new Map()
  out.forEach((r, i) => {
    const e = r?.epic
    if (!e) return
    const key = `${e.repo}#${e.number}`
    let x = epics.get(key)
    if (!x) epics.set(key, (x = { key, repo: e.repo, number: e.number, title: e.title, done: e.done, total: e.total, subs: e.subs ?? null, dirs: {}, nolaunch: {}, chats: [] }))
    if (!x.subs && Array.isArray(e.subs)) x.subs = e.subs
    Object.assign(x.dirs, e.dirs ?? {})
    Object.assign(x.nolaunch, e.nolaunch ?? {})
    const { w, title } = rows[i]
    x.chats.push({ workspaceId: w.id, name: title ? `${w.name} · ${title}` : w.name, branch: branchOf(w), issue: r.issue ?? null, repo: r.repo ?? null, state: w.status?.state ?? null })
  })
  const byPath = new Map(ws.map((w) => [real(w.path), w]))
  for (const x of epics.values()) {
    x.launchIn = {}
    for (const [repo, dir] of Object.entries(x.dirs)) {
      const w = byPath.get(real(dir))
      x.launchIn[repo] = w ? { workspaceId: w.id, name: w.name, dir } : { workspaceId: null, name: null, dir }
    }
  }
  const list = [...epics.values()].sort((a, b) => (a.done >= a.total) - (b.done >= b.total) || a.title.localeCompare(b.title))
  return { at: Date.now(), offline: out.some((r) => r?.offline), epics: list }
}

export default function activate(orca) {
  let last = null
  let inflight = null

  const refresh = () => {
    inflight ??= collect(orca)
      .then(async (res) => {
        last = res
        await orca.host.call('storage.set', { key: 'ultimo', value: res }).catch(() => {})
        orca.panels.post('epicas.changed', res)
        return res
      })
      .finally(() => { inflight = null })
    return inflight
  }

  orca.panels.handle('epicas.list', async (input) => {
    const { force } = input ?? {}
    if (!force && last && Date.now() - last.at < TTL) return last
    if (!last && !force) {
      // Primer pedido: lo guardado de la vez anterior al instante, y lo fresco llega con epicas.changed
      const saved = await orca.host.call('storage.get', { key: 'ultimo' }).catch(() => null)
      const value = saved?.value ?? saved
      if (value?.epics) { refresh().catch((e) => orca.log(`epicas: ${e.message}`)); return { ...value, stale: true } }
    }
    return refresh()
  })

  orca.panels.handle('epicas.launch', async (input) => {
    const { repo, number } = input ?? {}
    if (!Number.isInteger(number) || number <= 0 || typeof repo !== 'string') return { ok: false, error: 'issue inválido' }
    const x = last?.epics.find((e) => e.subs?.some((s) => s.repo === repo && s.number === number))
    if (!x) return { ok: false, error: `#${number} no está en ninguna épica cargada; actualizá` }
    if (x.nolaunch[repo]) return { ok: false, error: x.nolaunch[repo] }
    const where = x.launchIn[repo]
    if (!where?.workspaceId) return { ok: false, error: where ? `${where.dir} no está cargado en Orca` : `bk no sabe en qué carpeta lanzar ${repo}` }
    const { terminalId } = await orca.host.call('terminal.create', { workspaceId: where.workspaceId, title: `bk run ${number}`, command: `bk run ${number}` })
    await orca.host.call('terminal.focus', { terminalId }).catch(() => orca.host.call('workspace.open', { workspaceId: where.workspaceId }).catch(() => {}))
    last = null
    return { ok: true, terminalId, where: where.name }
  })

  orca.panels.handle('epicas.open', async (input) => {
    const { workspaceId } = input ?? {}
    if (typeof workspaceId !== 'string') return { ok: false, error: 'workspace inválido' }
    await orca.host.call('workspace.open', { workspaceId })
    return { ok: true }
  })

  // workspace creado o borrado: lo oye el panel (workspace:read) y pide con force
}
