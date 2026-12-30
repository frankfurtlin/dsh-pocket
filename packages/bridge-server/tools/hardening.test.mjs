/**
 * Regression tests for the bridge's WebSocket Origin check and session cache.
 *
 * Usage: node --test tools/hardening.test.mjs
 */

import test from 'node:test'
import assert from 'node:assert/strict'
import http from 'node:http'
import { WebSocket } from 'ws'
import { DEFAULTS, loadConfig } from '../src/config.js'
import { originMatchesHost, listen } from '../src/http.js'
import { createSessionVerifier } from '../src/session.js'

/**
 * Perform a WebSocket upgrade and report only its HTTP status.
 *
 * @param {string} url upgrade target
 * @param {Record<string, string>} [headers] extra request headers
 * @returns {Promise<{ status: number }>} 101 when accepted, otherwise the refusal status
 */
function upgrade(url, headers = {}) {
  return new Promise((resolve, reject) => {
    const ws = new WebSocket(url, { headers })
    let settled = false
    const finish = (value) => {
      if (settled) return
      settled = true
      ws.terminate()
      resolve(value)
    }
    ws.on('open', () => finish({ status: 101 }))
    ws.on('unexpected-response', (_req, res) => {
      res.resume()
      finish({ status: res.statusCode })
    })
    ws.on('error', (error) => {
      if (settled) return
      settled = true
      reject(error)
    })
  })
}

/**
 * Boot an in-process bridge for one test.
 *
 * @param {object} overrides config fields
 * @returns {Promise<Awaited<ReturnType<typeof listen>>>} listening handle
 */
async function boot(overrides) {
  return listen({ ...loadConfig({}), port: 0, allowUnauthenticated: true, ...overrides }, { log: () => {} })
}

test('defaults keep the positive session cache short and configurable', () => {
  assert.equal(DEFAULTS.sessionCacheMs, 15_000)
  assert.equal(loadConfig({}).sessionCacheMs, 15_000)
  assert.equal(loadConfig({ DSH_BRIDGE_SESSION_CACHE_MS: '2500' }).sessionCacheMs, 2500)
})

test('without a configured public origin, matching Origin/Host is accepted and cross-origin is refused', async (t) => {
  const handle = await boot({ publicOrigin: '' })
  t.after(() => handle.close())
  const port = handle.server.address().port
  const base = `http://127.0.0.1:${port}`
  const url = `ws://127.0.0.1:${port}/bridge/ws`

  assert.deepEqual(await upgrade(url, { origin: base }), { status: 101 })
  assert.deepEqual(await upgrade(url, { origin: 'https://evil.example' }), { status: 403 })
  assert.deepEqual(await upgrade(url, { origin: 'null' }), { status: 403 })
  assert.deepEqual(await upgrade(url, { origin: `http://127.0.0.1:${port + 1}` }), { status: 403 })
  // A proxy-supplied X-Forwarded-Host cannot make an untrusted Origin pass.
  assert.deepEqual(
    await upgrade(url, { origin: 'https://dsh.example.com', 'x-forwarded-host': 'dsh.example.com' }),
    { status: 403 },
  )
  // A non-browser client that sends no Origin cannot be a cross-site browser.
  assert.deepEqual(await upgrade(url), { status: 101 })
})

test('a configured public origin is still enforced exactly', async (t) => {
  const handle = await boot({ publicOrigin: 'https://dsh.example.com' })
  t.after(() => handle.close())
  const port = handle.server.address().port
  const url = `ws://127.0.0.1:${port}/bridge/ws`

  assert.deepEqual(await upgrade(url, { origin: 'https://dsh.example.com' }), { status: 101 })
  assert.deepEqual(await upgrade(url, { origin: 'https://evil.example' }), { status: 403 })
  assert.deepEqual(await upgrade(url, { origin: 'https://dsh.example.com/' }), { status: 403 })
  assert.deepEqual(await upgrade(url), { status: 403 })
})

test('originMatchesHost compares host and port, not scheme', () => {
  assert.equal(originMatchesHost('https://dsh.example.com', 'dsh.example.com'), true)
  assert.equal(originMatchesHost('https://dsh.example.com:443', 'dsh.example.com'), true)
  assert.equal(originMatchesHost('https://dsh.example.com', 'dsh.example.com:443'), true)
  assert.equal(originMatchesHost('http://127.0.0.1:3082', '127.0.0.1:3082'), true)
  assert.equal(originMatchesHost('https://dsh.example.com', 'dsh.example.com:3082'), false)
  assert.equal(originMatchesHost('https://evil.example', 'dsh.example.com'), false)
  assert.equal(originMatchesHost('https://user@dsh.example.com', 'dsh.example.com'), false)
  assert.equal(originMatchesHost('https://dsh.example.com/path', 'dsh.example.com'), false)
  assert.equal(originMatchesHost('null', 'dsh.example.com'), false)
  assert.equal(originMatchesHost(undefined, 'dsh.example.com'), false)
})

test('only successful gateway verdicts are cached, for the configured window', async (t) => {
  const hits = new Map()
  const gateway = http.createServer((req, res) => {
    const token = String(req.headers.cookie ?? '').replace(/^dsh_gateway_token=/, '')
    hits.set(token, (hits.get(token) ?? 0) + 1)
    if (token === 'good') {
      res.writeHead(200)
      res.end('ok')
      return
    }
    res.writeHead(302, { location: '/gateway/login' })
    res.end()
  })
  await new Promise((resolve) => gateway.listen(0, '127.0.0.1', resolve))
  t.after(() => new Promise((resolve) => gateway.close(resolve)))
  const gatewayBase = `http://127.0.0.1:${gateway.address().port}`
  const verifier = createSessionVerifier({ gatewayBase, sessionCacheMs: 40 })

  assert.deepEqual(await verifier.verify('good'), { ok: true, status: 200 })
  assert.deepEqual(await verifier.verify('good'), { ok: true, status: 200 })
  assert.equal(hits.get('good'), 1)

  await new Promise((resolve) => setTimeout(resolve, 70))
  assert.deepEqual(await verifier.verify('good'), { ok: true, status: 200 })
  assert.equal(hits.get('good'), 2)

  assert.equal((await verifier.verify('bad')).ok, false)
  assert.equal((await verifier.verify('bad')).ok, false)
  assert.equal(hits.get('bad'), 2)
  assert.equal((await verifier.verify('')).ok, false)
})
