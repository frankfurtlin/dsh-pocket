/**
 * Offline unit tests for the pure layers (no DSH, no model, no network):
 * config validation, summary request validation, caching, error mapping and
 * the Typert marker shape. Run with `node --test test/` from the plugin root.
 */

import assert from 'node:assert/strict'
import { test } from 'node:test'
import { BoundedCache } from '../lib/cache.js'
import { DEFAULTS, normalizeConfig } from '../lib/config.js'
import { CODES, PocketTranslateError, llmFailureOf, modelFailure } from '../lib/errors.js'
import { REMOTE_METHOD_DESCRIPTOR, bindTypertRemote, markRemoteMethods, remoteEndpointsOf } from '../lib/remote.js'
import { PocketTranslateService } from '../lib/service.js'
import {
  PROMPT_VERSION,
  SUMMARY_POINT_LIMIT,
  SUMMARY_POINT_MAX,
  SUMMARY_POINTS_MAX,
  SUMMARY_TLDR_MAX,
  buildSummaryMessages,
  buildSummarySystemPrompt,
  parseSummary,
  summaryCacheKey,
} from '../lib/summary.js'

test('config: defaults, overrides and unknown fields', () => {
  assert.equal(normalizeConfig(undefined).provider, 'opencode-go')
  assert.equal(normalizeConfig(undefined).model, 'qwen4-max')
  assert.equal(normalizeConfig(undefined).maxTextChars, 4000)
  const custom = normalizeConfig({ model: 'other-model', maxTextChars: 1000, chunkTimeoutMs: 5000, timeoutMs: 20000 })
  assert.equal(custom.model, 'other-model')
  assert.equal(custom.maxTextChars, 1000)
  assert.throws(() => normalizeConfig({ nope: 1 }), /unknown config field/)
  assert.throws(() => normalizeConfig({ maxTextChars: 1 }), /integer from 100/)
  assert.throws(() => normalizeConfig({ chunkTimeoutMs: 90000, timeoutMs: 10000 }), /must not exceed/)
})

test('cache: hit, expiry and LRU eviction', async () => {
  const cache = new BoundedCache({ maxEntries: 2, maxChars: 1000, ttlMs: 5 })
  assert.equal(cache.enabled, true)
  assert.equal(cache.get('a'), undefined)
  cache.set('a', '甲')
  assert.equal(cache.get('a'), '甲')
  cache.set('b', '乙')
  cache.set('c', '丙')
  assert.equal(cache.get('a'), undefined, 'oldest entry evicted')
  assert.equal(cache.get('c'), '丙')
  await new Promise(resolve => setTimeout(resolve, 10))
  assert.equal(cache.get('c'), undefined, 'expired entry is a miss')
  const stats = cache.stats()
  assert.equal(stats.expired, 1)
  assert.ok(stats.hits >= 2)
})

test('cache: disabled when a bound is zero', () => {
  const cache = new BoundedCache({ maxEntries: 0, maxChars: 100, ttlMs: 1000 })
  assert.equal(cache.enabled, false)
  cache.set('a', '甲')
  assert.equal(cache.get('a'), undefined)
})

test('errors: RemoteError-compatible shape and provider failure mapping', () => {
  const error = new PocketTranslateError(CODES.TIMEOUT, 'late', { timeoutMs: 5 })
  assert.equal(error.isDSHRemoteError, true)
  assert.equal(error.code, 'pocket-translate/timeout')
  assert.deepEqual(error.details, { timeoutMs: 5 })
  const llmError = Object.assign(new Error('no key'), { code: 'MISSING_CREDENTIAL', status: 401 })
  assert.deepEqual(llmFailureOf(llmError), { code: 'MISSING_CREDENTIAL', message: 'no key', status: 401 })
  const mapped = modelFailure(llmError, { stage: 'prepare', provider: 'p', model: 'm' })
  assert.equal(mapped.code, CODES.MODEL_FAILED)
  assert.equal(mapped.details.llmCode, 'MISSING_CREDENTIAL')
  assert.equal(mapped.details.status, 401)
  assert.equal(modelFailure(mapped, { stage: 'x' }), mapped, 'already diagnosable errors pass through')
})

/** Minimal Context stub: no llm service, so only validation paths run. */
function stubContext() {
  return { get: () => undefined }
}

test('limits: reports unavailable when the llm service is missing', async () => {
  const service = new PocketTranslateService(stubContext(), normalizeConfig(undefined), { version: 'test' })
  const limits = await service.limits()
  assert.equal(limits.available, false)
  assert.equal(limits.reason, 'llm-service-missing')
  assert.equal(limits.model, 'qwen4-max')
  assert.equal(limits.provider, 'opencode-go')
  assert.equal(limits.maxTextChars, DEFAULTS.maxTextChars)
  assert.deepEqual(Object.keys(limits.summary).sort(), ['cache', 'maxTexts', 'promptVersion'])
})

test('remote markers: binding and prototype descriptor match protocol v1', () => {
  class Sample {
    ping() { return 'pong' }
    echo(value) { return value }
  }
  markRemoteMethods(Sample.prototype, [{ method: 'ping' }, { method: 'echo' }])
  const descriptor = Object.getOwnPropertyDescriptor(Sample.prototype, REMOTE_METHOD_DESCRIPTOR)
  assert.equal(descriptor.value.version, 1)
  assert.deepEqual(descriptor.value.methods.map(marker => marker.method), ['ping', 'echo'])
  assert.deepEqual(descriptor.value.methods[0].invocation, { kind: 'direct' })
  assert.deepEqual(remoteEndpointsOf(Sample.prototype), [{ method: 'ping' }, { method: 'echo' }])
  const service = new Sample()
  assert.equal(bindTypertRemote(service, 'sample'), service)
  assert.deepEqual({ ...service.typertRemote }, { service, serviceKey: 'sample', namespace: 'sample' })
  // Re-marking is a no-op instead of a duplicate-marker failure.
  markRemoteMethods(Sample.prototype, [{ method: 'ping' }])
  assert.equal(remoteEndpointsOf(Sample.prototype).length, 2)
})

test('remote markers: the real service exports exactly the documented endpoints', () => {
  assert.deepEqual(remoteEndpointsOf(PocketTranslateService.prototype), [
    { method: 'limits' }, { method: 'summarize' }, { method: 'stats' },
  ])
})

test('translate is gone: no method, no endpoint, no limits field', async () => {
  const service = new PocketTranslateService(stubContext(), normalizeConfig(undefined), { version: 'test' })
  assert.equal(service.translate, undefined, 'the translate method was removed in 1.2.0')
  assert.equal(service.parseRequest, undefined, 'its request parser went with it')
  assert.ok(!remoteEndpointsOf(PocketTranslateService.prototype).some(endpoint => endpoint.method === 'translate'))
  const limits = await service.limits()
  assert.equal(limits.cache, undefined, 'the translation cache stats are gone from limits')
  assert.equal(limits.defaultTargetLanguage, DEFAULTS.defaultTargetLanguage, 'summary still resolves a target language')
  assert.equal(limits.summary.promptVersion, PROMPT_VERSION, 'summary limits stay')
})

// ── summarize: fixed prompt, strict parser, cache and failure isolation ──────

/** One scripted `llm` service: `answer(request, index)` returns the visible text. */
function scriptedLlm(answer) {
  const calls = []
  return {
    calls,
    stream(request) {
      const text = answer(request, calls.length)
      calls.push(request)
      return (async function* () {
        yield { type: 'text-delta', text }
        yield { type: 'usage', usage: { inputTokens: 11, outputTokens: 7 } }
        yield { type: 'finish', reason: { kind: 'stop' } }
      })()
    },
  }
}

/** Context exposing only the scripted llm service. */
function llmContext(llm) {
  return { get: (key) => (key === 'llm' ? llm : undefined) }
}

const GOOD_DETAIL_SECTIONS = [
  {
    h: '背景',
    p: '阿里云通义实验室在 2026 年 11 月 26 日发布 Qwen4-Max，这是 Qwen 系列第一个原生支持 1000000 token 上下文的稠密模型，单次最多输出 262144 token。官方博客称训练数据截止 2026 年 9 月，权重暂未开源，API 通过 opencode-go 路由与阿里云百炼提供。定价为输入每百万 token 0.4 美元、输出每百万 token 1.6 美元，比上一代 Qwen3.8-Max 低 20%，缓存命中的输入 token 按 0.1 美元计费。发布当天同步上线 Claude Code 与 DSH 两个客户端的兼容适配。',
  },
  {
    h: '核心内容',
    p: '官方公布三项主要变化：一是长上下文在 512000 token 之后的检索准确率保持在 96.8%，比 Qwen3.8-Max 高 7.2 个百分点；二是原生支持图片与 PDF 输入，单个请求最多 64 张图片或 8 份 PDF；三是 agent 工具调用改用 JSON Schema 校验，官方称在 SWE-bench Verified 上得分 72.4%，比上一代提升 5.1 个百分点。团队同时说明这次没有更换分词器，老提示词的 token 计数与上一代保持一致，上下文缓存默认开启，命中部分的延迟降低约 40%。',
  },
  {
    h: '关键数据',
    p: '关键数据：上下文窗口 1000000 token，最大输出 262144 token；输入每百万 token 0.4 美元、输出每百万 token 1.6 美元；SWE-bench Verified 72.4%、GPQA Diamond 84.1%、AIME 2026 91.3%；官方基准里推理吞吐是 Qwen3.8-Max 的 1.8 倍。模型已上线 opencode-go 与阿里云百炼，支持文本、图片、PDF 输入，单条请求最多 64 张图片。官方限制说明写明 1000000 token 窗口在并发超过 8 路时会降到 512000 token，需要提前申请提高配额。',
  },
]

const GOOD_SUMMARY = JSON.stringify({
  tldr: '阿里发布 Qwen4-Max，上下文窗口 100 万 token。',
  points: [
    'Qwen4-Max 上下文窗口 1000000 token，单次最多输出 262144 token。',
    '官方称在 SWE-bench Verified 上得分 72.4%，比上一代提升 5.1 个百分点。',
    '模型已在 opencode-go 路由上线，按 token 计费，支持文本与图片输入。',
  ],
  why: '如果你在用 DSH 或 Claude Code 这类编码 agent，长上下文直接影响一次能塞进多少仓库代码。',
  detail: { basis: 'fullText', sections: GOOD_DETAIL_SECTIONS },
})

test('summary: prompt version and the rules the product depends on', () => {
  assert.equal(PROMPT_VERSION, 'summary-v2')
  const prompt = buildSummarySystemPrompt({ targetLanguage: 'zh' })
  for (const phrase of ['3 到 5 条要点', '20-60 个字', '具体数字', '模型名', '不要编造', '严格 JSON', '不要 Markdown',
    '分段提炼', '3 到 6 段', '700-1500', 'basis', 'fullText', 'summary']) {
    assert.ok(prompt.includes(phrase), `prompt mentions ${phrase}`)
  }
  const withBody = buildSummaryMessages({ title: '标题甲', text: '正文乙', body: '原文丙' })
  assert.match(withBody[0].content[0].text, /原文：原文丙/)
  assert.match(withBody[0].content[0].text, /正文：正文乙/)
  const messages = buildSummaryMessages({ title: '标题甲', text: '正文乙' })
  assert.equal(messages.length, 1)
  assert.match(messages[0].content[0].text, /标题：标题甲/)
  assert.match(messages[0].content[0].text, /正文：正文乙/)
  const repaired = buildSummaryMessages({ title: '标题甲', text: '正文乙', repair: true })
  assert.match(repaired[0].content[0].text, /上一次输出不合格/)
})

test('summary: parses fenced JSON, strips markdown and clips long points', () => {
  const raw = [
    '好的，这是摘要：',
    '```json',
    JSON.stringify({
      tldr: '**DeepSeek 发布 V4.1 Flash**，主打长上下文。',
      points: [
        '上下文窗口 1000000 token，最大输出 384000 token，价格与上一代持平。',
        '- **SWE-bench** 得分 68.2%，比 V4 Pro 低 3.4 个百分点。',
        '`deepseek-v4.1-flash` 已上线 opencode-go 路由，支持文本与图片输入。',
        '额外第四条要点：训练数据截止 2026 年 9 月，权重未开源。',
        '额外第五条要点：官方博客给出 12 个 agent 场景的对比表格。',
        '第六条应被截断掉，因为上限是五条。',
      ],
      why: '**长上下文**直接影响一次能读多少仓库代码。',
    }),
    '```',
  ].join('\n')
  const summary = parseSummary(raw)
  assert.equal(summary.tldr, 'DeepSeek 发布 V4.1 Flash，主打长上下文。')
  assert.equal(summary.points.length, SUMMARY_POINTS_MAX)
  assert.ok(summary.points[0].includes('1000000'), 'numbers survive')
  assert.ok(summary.points[1].startsWith('SWE-bench'), 'list marker and bold are stripped')
  assert.ok(!summary.points[0].includes('**'))
  assert.ok(summary.why.includes('长上下文'))
  for (const point of summary.points) {
    assert.ok([...point].length <= SUMMARY_POINT_MAX, `point fits the ceiling: ${point}`)
  }
})

test('summary: rejects answers that are not a usable summary', () => {
  const cases = [
    'not json at all',
    '{"tldr": "x"}',
    JSON.stringify({ tldr: '', points: ['a'.repeat(30), 'b'.repeat(30), 'c'.repeat(30)], why: 'y' }),
    JSON.stringify({ tldr: '结论', points: ['太短', '也太短'], why: '理由' }),
    JSON.stringify({ tldr: '结论', points: ['一条足够长的要点'.repeat(3)], why: '理由' }),
    JSON.stringify({ tldr: '结论', points: ['a'.repeat(30), 'b'.repeat(30), 'c'.repeat(30)] }),
  ]
  for (const raw of cases) {
    assert.throws(() => parseSummary(raw), (error) => error.code === CODES.SUMMARY_PARSE, raw.slice(0, 40))
  }
})

test('summary: cache key covers title, text and prompt version', () => {
  const base = summaryCacheKey('标题', '正文')
  assert.equal(base, summaryCacheKey('标题', '正文'))
  assert.notEqual(base, summaryCacheKey('标题2', '正文'))
  assert.notEqual(base, summaryCacheKey('标题', '正文2'))
  assert.notEqual(base, summaryCacheKey('标题', '正文', 'summary-v3'))
  assert.notEqual(base, summaryCacheKey('标题', '正文', PROMPT_VERSION, '原文甲'))
  assert.notEqual(
    summaryCacheKey('标题', '正文', PROMPT_VERSION, '原文甲'),
    summaryCacheKey('标题', '正文', PROMPT_VERSION, '原文乙'),
  )
  assert.equal(
    summaryCacheKey('标题', '正文', PROMPT_VERSION, '原文甲'),
    summaryCacheKey('标题', '正文', PROMPT_VERSION, '原文甲'),
  )
  assert.match(base, /^[0-9a-f]{64}$/)
})

test('summarize: one summary per input, cache hit skips the model', async () => {
  const llm = scriptedLlm(() => GOOD_SUMMARY)
  const service = new PocketTranslateService(llmContext(llm), normalizeConfig(undefined), { version: 'test' })
  const first = await service.summarize(['正文一', '正文二'], ['标题一', '标题二'])
  assert.equal(first.length, 2)
  for (const summary of first) {
    assert.deepEqual(Object.keys(summary).sort(), ['detail', 'points', 'tldr', 'why'])
    assert.equal(summary.detail.basis, 'summary')
    assert.equal(summary.detail.sections.length, 3)
    assert.ok(summary.detail.chars >= 700 && summary.detail.chars <= 1500)
  }
  assert.equal(llm.calls.length, 2, 'two model calls for two uncached items')
  assert.match(llm.calls[0].messages[0].content[0].text, /标题：标题一/)
  assert.equal(llm.calls[0].system, buildSummarySystemPrompt({ targetLanguage: 'zh' }))

  const second = await service.summarize(['正文一', '正文二'], ['标题一', '标题二'])
  assert.deepEqual(second, first)
  assert.equal(llm.calls.length, 2, 'cache hit makes no model call')
  assert.equal(service.statsSnapshot().summaryCacheHits, 2)
})

test('summarize: a parse failure is retried once, then isolated', async () => {
  const llm = scriptedLlm((request) => {
    const text = request.messages[0].content[0].text
    const retry = text.includes('上一次输出不合格')
    // Item one: unusable on the first attempt, usable on the retry.
    if (text.includes('正文一')) return retry ? GOOD_SUMMARY : '抱歉，我无法输出 JSON。'
    // Item two: never usable, both attempts.
    return '{"tldr": "", "points": []}'
  })
  const service = new PocketTranslateService(llmContext(llm), normalizeConfig(undefined), { version: 'test' })
  const result = await service.summarize(['正文一', '正文二'], ['标题一', '标题二'])
  assert.equal(result.length, 2)
  assert.ok(result[0] !== null, 'retry recovers the first item')
  assert.equal(result[1], null, 'the second item is null, not an exception')
  assert.equal(llm.calls.length, 4, 'two items × at most two attempts')
  assert.equal(service.statsSnapshot().summaryFailures, 1)
  assert.ok(
    llm.calls.some(request => request.messages[0].content[0].text.includes('上一次输出不合格')),
    'the retry carries the repair instruction',
  )
})

test('summarize: empty texts and bad shapes never reach the model', async () => {
  const llm = scriptedLlm(() => GOOD_SUMMARY)
  const service = new PocketTranslateService(llmContext(llm), normalizeConfig(undefined), { version: 'test' })
  assert.deepEqual(await service.summarize(['', '  ']), [null, null])
  assert.equal(llm.calls.length, 0)
  await assert.rejects(service.summarize([]), (error) => error.code === CODES.INVALID_REQUEST)
  await assert.rejects(service.summarize(undefined), (error) => error.code === CODES.INVALID_REQUEST)
  await assert.rejects(service.summarize(['a', 2]), (error) => error.code === CODES.INVALID_REQUEST)
  await assert.rejects(service.summarize(['a'], ['标题', '多出来的']), (error) => error.code === CODES.INVALID_REQUEST)
  await assert.rejects(service.summarize(['a'], undefined, 'not a tag'), (error) => error.code === CODES.INVALID_REQUEST)
})

test('summarize: titles are optional and short arrays are padded', async () => {
  const llm = scriptedLlm(() => GOOD_SUMMARY)
  const service = new PocketTranslateService(llmContext(llm), normalizeConfig(undefined), { version: 'test' })
  const result = await service.summarize(['正文一', '正文二'])
  assert.equal(result.length, 2)
  assert.match(llm.calls[0].messages[0].content[0].text, /^正文：正文一/)
  await service.summarize(['正文三'], ['标题三'])
  assert.match(llm.calls[2].messages[0].content[0].text, /标题：标题三/)
})

test('summarize: a full-text body switches detail to fullText and keys the cache separately', async () => {
  const llm = scriptedLlm(() => GOOD_SUMMARY)
  const service = new PocketTranslateService(llmContext(llm), normalizeConfig(undefined), { version: 'test' })
  const first = await service.summarize(['正文一'], ['标题一'], undefined, [{ text: '原文甲正文' }])
  assert.match(llm.calls[0].messages[0].content[0].text, /原文：原文甲正文/)
  assert.equal(first[0].detail.basis, 'fullText')
  const same = await service.summarize(['正文一'], ['标题一'], undefined, [{ text: '原文甲正文' }])
  assert.equal(llm.calls.length, 1, 'unchanged body hits the cache')
  assert.deepEqual(same, first)
  await service.summarize(['正文一'], ['标题一'], undefined, [{ text: '原文乙正文' }])
  assert.equal(llm.calls.length, 2, 'a changed body invalidates the cache')
  await assert.rejects(service.summarize(['正文一'], undefined, undefined, 'nope'),
    (error) => error.code === CODES.INVALID_REQUEST)
})

test('summary: an over-long headline is retried strictly, clipped leniently', () => {
  const longTldr = '这是一句明显超过六十六个字上限的结论，'.repeat(4)
  const points = ['第一条要点内容足够长可以用于测试解析逻辑是否正常。', '第二条要点内容也足够长用于测试解析逻辑。', '第三条要点内容同样足够长用于测试。']
  const raw = JSON.stringify({ tldr: longTldr, points, why: '理由。' })
  assert.throws(() => parseSummary(raw), (error) => error.code === CODES.SUMMARY_PARSE
    && error.details.field === 'tldr')
  const lenient = parseSummary(raw, { strict: false })
  assert.ok([...lenient.tldr].length <= SUMMARY_TLDR_MAX)
  assert.ok(!/[，、,：:；;]$/u.test(lenient.tldr), `no dangling separator: ${lenient.tldr}`)
  assert.equal(lenient.points.length, 3)
})

test('summary: an over-long point is split into two complete clauses', () => {
  const longPoint = 'Amodei 发布《We Must Pace the Frontier, Part 2》，提出风险评估要求、政府测试与审计、员工级权限的嵌入评估员、防止完全 RSI 的速度限制以及基于能力门槛的前沿发展限速'
  const raw = JSON.stringify({
    tldr: 'Dario Amodei 提出五项前沿 AI 立法原则。',
    points: [longPoint, 'Anthropic 因误用分类器未达标推迟了新模型发布。', '公司设立 14 天 RSI 等待期。'],
    why: '监管框架正在从讨论走向具体条款设计。',
  })
  const summary = parseSummary(raw)
  assert.equal(summary.points.length, 4, 'one long point became two')
  for (const point of summary.points) {
    assert.ok([...point].length <= SUMMARY_POINT_LIMIT, `point within the ceiling: ${point}`)
    assert.ok(!/[，、,：:；;]$/u.test(point), `no dangling separator: ${point}`)
  }
  const joined = summary.points.join('')
  for (const fact of ['风险评估要求', '政府测试与审计', 'RSI 的速度限制', '前沿发展限速']) {
    assert.ok(joined.includes(fact), `fact survives: ${fact}`)
  }
})

test('summary: a full list clips instead of splitting, and never keeps a dangling separator', () => {
  const longPoint = 'Amodei 发布《We Must Pace the Frontier, Part 2》，提出风险评估要求、政府测试与审计、员工级权限的嵌入评估员、防止完全 RSI 的速度限制以及基于能力门槛的前沿发展限速'
  const raw = JSON.stringify({
    tldr: '结论。',
    points: [longPoint, '第二条要点内容足够长可以用于测试解析。', '第三条要点内容足够长可以用于测试。', '第四条要点内容足够长可以用于测试。', '第五条要点内容足够长可以用于测试。'],
    why: '理由。',
  })
  const summary = parseSummary(raw)
  assert.equal(summary.points.length, SUMMARY_POINTS_MAX)
  for (const point of summary.points) {
    assert.ok([...point].length <= SUMMARY_POINT_LIMIT)
    assert.ok(!/[，、,：:；;]$/u.test(point), `no dangling separator: ${point}`)
  }
})
