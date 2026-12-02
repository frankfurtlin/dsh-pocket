#!/usr/bin/env node
/**
 * Live HTTP verification for the `pocketLlm/complete` Remote method.
 *
 * It performs the same two-step authentication a browser does:
 *   1. exchange the process launch token for a signed API cookie on `/connect`
 *   2. POST a `{ type: 'client-request', … }` envelope to `/api/pocketLlm/complete`
 *
 * The token and the cookie are never printed: pass the token through
 * `DSH_LAUNCH_TOKEN` or let the script read the newest `dsh web: …?token=…` line
 * from the service journal.
 *
 * Usage:
 *   node verify/complete-live.mjs --journal
 *   node verify/complete-live.mjs --text "…" --system "…" --json
 */

import { execFileSync } from 'node:child_process'
import { randomUUID } from 'node:crypto'

const NAMESPACE = 'pocketLlm'
const DEFAULT_SYSTEM = '你是连通性探针。只输出一行 JSON：{"ok":true}'
const DEFAULT_TEXT = 'ping'

/**
 * Parse `--flag value` pairs.
 * @param {string[]} argv - process arguments after the script.
 * @returns {Record<string, string | true>}
 */
function parseArgs(argv) {
  const args = {}
  for (let index = 0; index < argv.length; index++) {
    const token = argv[index]
    if (!token.startsWith('--')) continue
    const key = token.slice(2)
    const next = argv[index + 1]
    if (next === undefined || next.startsWith('--')) {
      args[key] = true
      continue
    }
    args[key] = next
    index++
  }
  return args
}

/**
 * Read the newest launch token out of the systemd journal.
 * @param {string} unit - service unit name.
 * @returns {string}
 */
function tokenFromJournal(unit) {
  const output = execFileSync('journalctl', ['-u', unit, '--no-pager', '-n', '2000'], { encoding: 'utf8' })
  const found = [...output.matchAll(/dsh web: https?:\/\/[^\s]*[?&]token=([^\s&"]+)/g)]
  if (found.length === 0) throw new Error(`no launch token in the ${unit} journal`)
  return found[found.length - 1][1]
}

/**
 * Exchange the launch token for the API cookie.
 * @param {string} baseUrl - host origin.
 * @param {string} token - launch token.
 * @returns {Promise<string>}
 */
async function apiCookie(baseUrl, token) {
  const response = await fetch(new URL(`/connect?token=${encodeURIComponent(token)}&interactions=none`, baseUrl), {
    redirect: 'manual',
  })
  const cookies = response.headers.getSetCookie?.() ?? []
  if (cookies.length === 0) throw new Error(`/connect returned HTTP ${response.status} without a cookie`)
  return cookies.map(value => value.split(';', 1)[0]).join('; ')
}

/**
 * Call one Remote method.
 * @param {string} baseUrl - host origin.
 * @param {string} cookie - API cookie.
 * @param {string} method - exported endpoint.
 * @param {Record<string, unknown>} args - named wire arguments.
 * @returns {Promise<{status: number, value?: unknown, error?: object, ms: number}>}
 */
async function callRemote(baseUrl, cookie, method, args) {
  const endpoint = `${NAMESPACE}/${method}`
  const body = { type: 'client-request', rpcId: randomUUID(), method: endpoint, payload: { args } }
  const started = process.hrtime.bigint()
  const response = await fetch(new URL(`/api/${endpoint}`, baseUrl), {
    method: 'POST',
    headers: { 'content-type': 'application/json', cookie },
    body: JSON.stringify(body),
  })
  const text = await response.text()
  const ms = Math.round(Number(process.hrtime.bigint() - started) / 1e6)
  let parsed
  try {
    parsed = JSON.parse(text)
  } catch {
    throw new Error(`HTTP ${response.status}: response is not JSON: ${text.slice(0, 300)}`)
  }
  const result = parsed?.result
  if (result === undefined) throw new Error(`HTTP ${response.status}: unexpected envelope ${text.slice(0, 300)}`)
  return { status: response.status, ms, ...(result.ok === true ? { value: result.value } : { error: result.error }) }
}

async function main() {
  const args = parseArgs(process.argv.slice(2))
  const baseUrl = typeof args.url === 'string' ? args.url : 'http://127.0.0.1:3080'
  const unit = typeof args.unit === 'string' ? args.unit : 'deepseek-harness.service'
  const system = typeof args.system === 'string' ? args.system : DEFAULT_SYSTEM
  const text = typeof args.text === 'string' ? args.text : DEFAULT_TEXT

  let token = process.env.DSH_LAUNCH_TOKEN
  let tokenSource = 'env'
  if (token === undefined || token.length === 0) {
    token = tokenFromJournal(unit)
    tokenSource = 'journal'
  }
  const cookie = await apiCookie(baseUrl, token)

  const info = await callRemote(baseUrl, cookie, 'info', {})
  const answer = await callRemote(baseUrl, cookie, 'complete', {
    system,
    messages: [{ role: 'user', content: [{ type: 'text', text }] }],
    maxOutputTokens: 512,
  })

  const report = {
    baseUrl,
    tokenSource,
    token: `«redacted ${token.length} chars»`,
    cookie: `«redacted ${cookie.length} chars»`,
    provider: info.value?.provider,
    model: info.value?.model,
    available: info.value?.available,
    elapsedMs: answer.ms,
    stats: info.value?.stats,
    answer: answer.value ?? answer.error,
  }
  if (args.json === true) {
    console.log(JSON.stringify(report, null, 2))
  } else {
    console.log(`bridge: ${report.provider}/${report.model} (available=${report.available})`)
    console.log(`complete: HTTP ${answer.status} in ${answer.ms} ms`)
    console.log(JSON.stringify(report.answer, null, 2))
  }
  if (answer.error !== undefined) process.exitCode = 1
}

await main()
