/**
 * HTTP + WebSocket surface: the MCP endpoint for the DSH agent and the
 * authenticated WebSocket endpoint phones connect to.
 *
 * @module dsh-pocket-bridge/http
 */

import http from 'node:http'
import { createRequire } from 'node:module'
import { WebSocketServer } from 'ws'
import { PhoneRegistry } from './phones.js'
import { createTools } from './tools.js'
import { createMcpHandler } from './mcp.js'
import { createSessionVerifier, tokenFromCookie } from './session.js'
import { serveDownload } from './download.js'

const require = createRequire(import.meta.url)
const { version } = require('../package.json')

/**
 * Compose the server without binding it (used by tests and by `listen`).
 *
 * @param {import('./config.js').Config} config resolved configuration
 * @param {{ log?: (line: string) => void }} [options] optional logger
 * @returns {{ server: import('node:http').Server, phones: PhoneRegistry, wss: WebSocketServer }} composed pieces
 */
const LOOPBACK = new Set(['127.0.0.1', '::1', '::ffff:127.0.0.1'])

/** Whether [address] is the loopback interface. */
const isLoopback = (address) => LOOPBACK.has(address ?? '')

/**
 * Whether a WebSocket `Origin` names the same host and port as the request's
 * `Host` header. The scheme is intentionally not compared because TLS
 * terminates at the user's reverse proxy; browsers still send `Origin` on
 * WebSocket upgrades, so a cross-site page is rejected by the host/port
 * mismatch. A missing `Origin` is not something a browser can produce; callers
 * decide whether to allow non-browser clients.
 *
 * @param {string | undefined} origin raw `Origin` header
 * @param {string | undefined} hostHeader raw `Host` header
 * @returns {boolean} true when the origin names the request host and port
 */
export function originMatchesHost(origin, hostHeader) {
  if (typeof origin !== 'string' || typeof hostHeader !== 'string') return false
  if (origin === '' || hostHeader === '' || !/^[^/?#@\s]+$/.test(hostHeader)) return false
  let parsedOrigin
  try {
    parsedOrigin = new URL(origin)
  } catch {
    return false
  }
  if (parsedOrigin.protocol !== 'http:' && parsedOrigin.protocol !== 'https:') return false
  if (parsedOrigin.username || parsedOrigin.password) return false
  if (parsedOrigin.pathname !== '/' || parsedOrigin.search || parsedOrigin.hash) return false
  let parsedHost
  try {
    parsedHost = new URL(`${parsedOrigin.protocol}//${hostHeader}`)
  } catch {
    return false
  }
  return parsedOrigin.host === parsedHost.host
}

export function createServer(config, options = {}) {
  const log = options.log ?? ((line) => console.log(`[bridge] ${line}`))
  const phones = new PhoneRegistry({ callTimeoutMs: config.callTimeoutMs, maxMessageBytes: config.maxMessageBytes })
  const sessions = createSessionVerifier({ gatewayBase: config.gatewayBase, sessionCacheMs: config.sessionCacheMs })
  const mcp = createMcpHandler({ tools: createTools(phones), serverInfo: { name: 'dsh-pocket-bridge', version } })

  const server = http.createServer((req, res) => {
    const path = (req.url ?? '/').split('?')[0]
    if (path === '/healthz') {
      res.writeHead(200, { 'content-type': 'application/json' })
      res.end(JSON.stringify({ ok: true, service: 'dsh-pocket-bridge', phones: phones.list().length, version }))
      return
    }
    if (path === config.mcpPath) {
      // The MCP endpoint carries no session check: it exists for the DSH process on
      // this host. Refuse anything that did not arrive over loopback, so changing
      // the bind address or putting a proxy in front cannot expose it.
      if (!isLoopback(req.socket.remoteAddress)) {
        log(`mcp refused from ${req.socket.remoteAddress ?? 'unknown'}`)
        res.writeHead(403, { 'content-type': 'text/plain; charset=utf-8' }).end('mcp is loopback-only\n')
        return
      }
      mcp(req, res).catch((error) => {
        log(`mcp failure: ${String(error)}`)
        if (!res.headersSent) res.writeHead(500).end()
      })
      return
    }
    if (config.downloadDir && (path === config.downloadPath || path.startsWith(`${config.downloadPath}/`))) {
      serveDownload(req, res, {
        dir: config.downloadDir,
        basePath: config.downloadPath,
        verify: sessions.verify,
        allowUnauthenticated: config.allowUnauthenticated,
        log,
      }).catch((error) => {
        log(`download failure: ${String(error)}`)
        if (!res.headersSent) res.writeHead(500).end()
      })
      return
    }
    res.writeHead(404, { 'content-type': 'application/json' })
    res.end(
      JSON.stringify({
        error: 'not found',
        routes: ['/healthz', config.mcpPath, config.wsPath, ...(config.downloadDir ? [`${config.downloadPath}/<file>`] : [])],
      }),
    )
  })

  const wss = new WebSocketServer({ noServer: true, maxPayload: config.maxMessageBytes })

  server.on('upgrade', (req, socket, head) => {
   try {
    const url = new URL(req.url ?? '/', 'http://localhost')
    if (url.pathname !== config.wsPath) {
      socket.destroy()
      return
    }
    const origin = req.headers.origin
    // Configured public origin stays an exact match. Without it, a present
    // Origin must match the request Host (same-origin fallback); an absent
    // Origin is left to non-browser clients, which a browser cannot forge.
    const allowedOrigin = config.publicOrigin
      ? origin === config.publicOrigin
      : origin === undefined || originMatchesHost(origin, req.headers.host)
    if (!allowedOrigin) {
      log(
        config.publicOrigin
          ? `reject upgrade: origin ${JSON.stringify(origin ?? null)} != ${config.publicOrigin}`
          : `reject upgrade: origin ${JSON.stringify(origin ?? null)} does not match host ${JSON.stringify(req.headers.host ?? null)}`,
      )
      socket.write('HTTP/1.1 403 Forbidden\r\n\r\n')
      socket.destroy()
      return
    }
    const token = tokenFromCookie(req.headers.cookie)
    if (config.allowUnauthenticated && !token) {
      wss.handleUpgrade(req, socket, head, (ws) => wss.emit('connection', ws, req))
      return
    }
    sessions.verify(token)
      .then((verdict) => {
        if (!verdict.ok) {
          log(`reject upgrade: ${verdict.reason ?? 'unauthorized'}${verdict.status ? ` (status ${verdict.status})` : ''}`)
          socket.write('HTTP/1.1 401 Unauthorized\r\n\r\n')
          socket.destroy()
          return
        }
        wss.handleUpgrade(req, socket, head, (ws) => wss.emit('connection', ws, req))
      })
      .catch((error) => {
        log(`upgrade error: ${String(error)}`)
        socket.destroy()
      })
   } catch (error) {
     // A throw here must never take the whole bridge down.
     log(`upgrade handler threw: ${String(error)}`)
     socket.destroy()
   }
  })

  wss.on('connection', (ws) => {
    /** @type {object | null} */
    let conn = null
    ws.isAlive = true
    ws.on('pong', () => {
      ws.isAlive = true
      if (conn) phones.touch(conn)
    })
    ws.on('message', (data) => {
      const text = data.toString()
      if (!conn) {
        let msg
        try {
          msg = JSON.parse(text)
        } catch {
          return
        }
        if (msg?.t !== 'hello') return
        conn = phones.attach(ws, msg)
        log(`phone connected: ${conn.id} (${conn.name}, ${conn.model}) caps=${conn.caps.join(',') || 'none'}`)
        ws.send(JSON.stringify({ t: 'welcome', id: conn.id, heartbeat_ms: config.heartbeatMs }))
        return
      }
      phones.onMessage(conn, text)
    })
    const fail = (reason) => () => {
      if (conn) log(`phone disconnected: ${conn.id} (${reason})`)
      phones.detach(conn ?? { id: 'unknown', ws, pending: new Map() }, reason)
    }
    ws.on('close', fail('closed'))
    ws.on('error', fail('error'))
  })

  const heartbeat = setInterval(() => {
    for (const ws of wss.clients) {
      if (ws.isAlive === false) {
        ws.terminate()
        continue
      }
      ws.isAlive = false
      ws.ping()
    }
  }, config.heartbeatMs)
  heartbeat.unref?.()

  server.on('close', () => {
    clearInterval(heartbeat)
    for (const ws of wss.clients) ws.terminate()
  })

  return { server, phones, wss }
}

/**
 * Bind the bridge to its configured host and port.
 *
 * @param {import('./config.js').Config} config resolved configuration
 * @param {{ log?: (line: string) => void }} [options] optional logger
 * @returns {Promise<{ server: import('node:http').Server, phones: PhoneRegistry, url: string, close: () => Promise<void> }>} listening handle
 */
export function listen(config, options = {}) {
  const { server, phones } = createServer(config, options)
  return new Promise((resolve, reject) => {
    server.once('error', reject)
    server.listen(config.port, config.host, () => {
      const url = `http://${config.host}:${config.port}`
      resolve({
        server,
        phones,
        url,
        close: () =>
          new Promise((done) => {
            server.close(() => done())
            server.closeAllConnections?.()
          }),
      })
    })
  })
}
