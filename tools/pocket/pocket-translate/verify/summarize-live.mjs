#!/usr/bin/env node
/**
 * Live HTTP verification for the `pocketTranslate/summarize` Remote method.
 *
 * It performs the same two-step authentication a browser does:
 *   1. exchange the process launch token for a signed API cookie on `/connect`
 *   2. POST a `{ type: 'client-request', … }` envelope to `/api/pocketTranslate/summarize`
 *
 * The token and the cookie are never printed: pass the token through
 * `DSH_LAUNCH_TOKEN` or let the script read the newest `dsh web: …?token=…` line
 * from the service journal.
 *
 * Usage:
 *   node verify/summarize-live.mjs --journal --url http://127.0.0.1:3080
 *   node verify/summarize-live.mjs --text "…" --title "…" --json
 *   DSH_LAUNCH_TOKEN=… node verify/summarize-live.mjs --sample
 */

import { execFileSync } from 'node:child_process'
import { randomUUID } from 'node:crypto'

const NAMESPACE = 'pocketTranslate'

/** A small, number-rich sample so the output can be judged for information density. */
const SAMPLE = [
  {
    title: 'Anthropic 发布 Claude 新模型与定价调整',
    text: 'Anthropic 发布了 Claude 系列新模型，上下文窗口 200000 token，最大输出 64000 token。'
      + '官方称在 SWE-bench Verified 上得分 72.4%，比上一代提升 5.1 个百分点，输入价格每百万 token 3 美元、输出 15 美元。'
      + '新模型已上线 API 与 Claude Code，支持文本与图片输入。',
  },
  {
    title: '字节 Seed 发布 Seed Audio 1.5',
    text: '字节 Seed 发布音频生成模型 Seed Audio 1.5，单次生成时长从约 2 分钟提升到 6 分钟，'
      + '新增视频模态参考，支持 30 多个语种的视频翻配，可独立输出人声、音效、环境声等分轨；'
      + '官方评测纯人声分轨可用率超过 96%，各时间戳控制任务可用率均超过 85%。已上线即梦、剪映，API 本周上线火山引擎。',
  },
]

/**
 * Parse `--flag value` pairs.
 * @param {string[]} argv - process arguments after the script.
 * @returns {Record<string, string | true>}
 */
function parseArgs(argv) {
  /** @type {Record<string, string | true>} */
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
 * Newest launch token printed by `dsh web` for the running service.
 * @param {string} unit - systemd unit name.
 * @returns {string}
 */
function tokenFromJournal(unit) {
  const output = execFileSync('journalctl', ['-u', unit, '--no-pager', '-n', '5000'], { encoding: 'utf8' })
  const matches = [...output.matchAll(/dsh web: https?:\/\/[^\s]*[?&]token=([^\s&"]+)/g)]
  if (matches.length === 0) throw new Error(`no "dsh web: …?token=…" line in the last 5000 journal lines of ${unit}`)
  return matches[matches.length - 1][1]
}

/**
 * Exchange the launch token for an API cookie.
 * @param {string} baseUrl - application origin.
 * @param {string} token - process launch token.
 * @returns {Promise<string>} `Cookie` header value.
 */
async function apiCookie(baseUrl, token) {
  const url = new URL('/connect', baseUrl)
  url.searchParams.set('token', token)
  url.searchParams.set('interactions', 'none')
  const response = await fetch(url, { method: 'GET', redirect: 'manual' })
  const cookies = typeof response.headers.getSetCookie === 'function'
    ? response.headers.getSetCookie()
    : [response.headers.get('set-cookie') ?? ''].filter(Boolean)
  const pairs = cookies.map(value => value.split(';', 1)[0].trim()).filter(value => value.includes('='))
  if (response.status !== 302 && response.status !== 200) {
    throw new Error(`/connect rejected the launch token: HTTP ${response.status}`)
  }
  if (pairs.length === 0) throw new Error('/connect returned no session cookie')
  return pairs.join('; ')
}

/**
 * One Remote call over the shared `/api` channel.
 * @param {string} baseUrl - application origin.
 * @param {string} cookie - API cookie.
 * @param {string} method - exported endpoint, e.g. `summarize`.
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

  const inputs = typeof args.text === 'string'
    ? [{ title: typeof args.title === 'string' ? args.title : '', text: args.text }]
    : SAMPLE

  let token = process.env.DSH_LAUNCH_TOKEN
  let tokenSource = 'env'
  if (token === undefined || token.length === 0) {
    token = tokenFromJournal(unit)
    tokenSource = 'journal'
  }
  const cookie = await apiCookie(baseUrl, token)

  const limits = await callRemote(baseUrl, cookie, 'limits', {})
  const before = await callRemote(baseUrl, cookie, 'stats', {})
  const summary = await callRemote(baseUrl, cookie, 'summarize', {
    texts: inputs.map(entry => entry.text),
    titles: inputs.map(entry => entry.title),
  })
  const after = await callRemote(baseUrl, cookie, 'stats', {})

  const report = {
    baseUrl,
    tokenSource,
    token: `«redacted ${token.length} chars»`,
    cookie: `«redacted ${cookie.length} chars»`,
    model: limits.value?.model,
    available: limits.value?.available,
    promptVersion: limits.value?.summary?.promptVersion,
    elapsedMs: summary.ms,
    statsBefore: before.value,
    statsAfter: after.value,
    summary: summary.value ?? summary.error,
  }
  if (args.json === true) {
    console.log(JSON.stringify(report, null, 2))
  } else {
    console.log(`model: ${report.model} (available=${report.available}, prompt=${report.promptVersion})`)
    console.log(`summarize: HTTP ${summary.status} in ${summary.ms} ms`)
    console.log(JSON.stringify(report.summary, null, 2))
    const generated = (after.value?.summaryGenerated ?? 0) - (before.value?.summaryGenerated ?? 0)
    const failures = (after.value?.summaryFailures ?? 0) - (before.value?.summaryFailures ?? 0)
    console.log(`counters: generated=${generated} failed=${failures} modelCalls=${after.value?.modelCalls}`)
  }
  if (summary.error !== undefined) process.exitCode = 1
}

await main()
