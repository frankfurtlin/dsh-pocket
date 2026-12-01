/**
 * The `pocketTranslate` service: Remote methods, validation, caching and the
 * bounded one-shot model pipeline.
 * @module dsh-pocket-translate/service
 */

import { BoundedCache } from './cache.js'
import { LANGUAGE_TAG, normalizeLanguageTag } from './config.js'
import { CODES, PocketTranslateError } from './errors.js'
import { runModel } from './llm.js'
import { markRemoteMethods } from './remote.js'
import {
  DETAIL_BODY_MAX,
  PROMPT_VERSION,
  buildSummaryMessages,
  buildSummarySystemPrompt,
  parseSummary,
  summaryCacheKey,
} from './summary.js'

/** Request fields `summarize` accepts. `articles` carries the fetched full text. */
const SUMMARY_REQUEST_FIELDS = new Set(['texts', 'titles', 'targetLanguage', 'articles'])

/** Deadline for the availability probe in `limits()`. */
const AVAILABILITY_PROBE_MS = 3000

/**
 * Counting semaphore bounding model requests across concurrent Remote calls.
 */
class Semaphore {
  /** @param {number} limit - maximum concurrent holders. */
  constructor(limit) {
    this.limit = limit
    this.active = 0
    /** @type {Array<() => void>} */
    this.waiting = []
  }

  /** @returns {Promise<() => void>} release callback. */
  acquire() {
    if (this.active < this.limit) {
      this.active++
      return Promise.resolve(() => this.release())
    }
    return new Promise((resolve) => {
      this.waiting.push(() => {
        this.active++
        resolve(() => this.release())
      })
    })
  }

  /** @returns {void} */
  release() {
    this.active--
    const next = this.waiting.shift()
    if (next !== undefined) next()
  }
}

/**
 * Reject one invalid request with the documented code.
 * @param {string} message - diagnostic.
 * @param {Record<string, unknown>} [details] - structured facts.
 * @returns {never}
 */
function invalidRequest(message, details = {}) {
  throw new PocketTranslateError(CODES.INVALID_REQUEST, message, { stage: 'validate', ...details })
}

/**
 * The service object registered as `ctx.pocketTranslate` and exported as the
 * `pocketTranslate` Remote namespace.
 */
export class PocketTranslateService {
  /**
   * @param {import('@deepseek-ai/cordis').Context} ctx - owning plugin Context.
   * @param {import('./config.js').PocketTranslateConfig} config - normalized config.
   * @param {{version: string}} meta - plugin identity for `limits()`.
   */
  constructor(ctx, config, meta) {
    this.ctx = ctx
    this.config = config
    this.meta = meta
    /** Optional Cordis logger supplied by `index.js`; unit tests omit it. */
    this.logger = meta?.logger ?? null
    this.summaryCache = new BoundedCache({
      maxEntries: config.cacheMaxEntries,
      maxChars: config.cacheMaxChars,
      ttlMs: config.cacheTtlMs,
    })
    this.semaphore = new Semaphore(config.maxConcurrent)
    this.startedAt = Date.now()
    this.counters = {
      modelCalls: 0,
      promptTokens: 0,
      completionTokens: 0,
      cacheReadTokens: 0,
      cacheWriteTokens: 0,
      lastUsage: null,
      lastModelMs: 0,
      summaryCalls: 0,
      summaryGenerated: 0,
      summaryCacheHits: 0,
      summaryFailures: 0,
      lastSummaryError: null,
      lastSummaryMs: 0,
    }
  }

  /**
   * Report the service limits and whether this process can actually summarise.
   * @returns {Promise<Record<string, unknown>>} limits consumed by the digest publisher.
   */
  async limits() {
    const { provider, model } = this.config
    const llm = this.ctx.get('llm', false)
    const availability = this.availabilityOf(llm)
    let modelListed
    if (availability.available && typeof llm.listModels === 'function') {
      try {
        const models = await withDeadline(Promise.resolve(llm.listModels(provider)), AVAILABILITY_PROBE_MS)
        modelListed = Array.isArray(models)
          && models.some(entry => (typeof entry === 'string' ? entry : entry?.id) === model)
      } catch {
        // A catalog probe failure is not proof of unavailability.
        modelListed = undefined
      }
    }
    const available = availability.available && modelListed !== false
    return {
      available,
      model,
      provider,
      maxTextChars: this.config.maxTextChars,
      maxTexts: this.config.maxTexts,
      maxTotalChars: this.config.maxTotalChars,
      timeoutMs: this.config.timeoutMs,
      maxOutputTokens: this.config.maxOutputTokens,
      defaultTargetLanguage: this.config.defaultTargetLanguage,
      modelListed,
      ...(available ? {} : { reason: availability.reason ?? 'model-not-listed' }),
      pipeline: 'one-shot',
      summary: {
        promptVersion: PROMPT_VERSION,
        maxTexts: this.config.maxTexts,
        cache: this.summaryCache.stats(),
      },
      stats: this.statsSnapshot(),
      version: this.meta.version,
    }
  }

  /**
   * Summarise one item or a batch of items into `{tldr, points, why}` objects.
   *
   * The result array is always as long as `texts`. One item that fails (model
   * error, deadline, or an answer that stays unparseable after one retry)
   * becomes `null` and never rejects the batch, so a caller publishing a digest
   * can keep the other items. Successful answers are cached by
   * `sha256(title + text + promptVersion)`.
   * @param {string[]} texts - bodies to summarise.
   * @param {string[]} [titles] - parallel titles; shorter arrays are padded with `''`.
   * @param {string} [targetLanguage] - target language tag; defaults to config.
   * @param {Array<{text?: string}>} [articles] - parallel full texts; same length rule as `titles`.
   * @param {AbortSignal} [signal] - carrier cancellation injected by the Gateway.
   * @returns {Promise<Array<{tldr: string, points: string[], why: string, detail: object | null} | null>>} one result per input.
   */
  async summarize(texts, titles, targetLanguage, articles, signal) {
    const request = {}
    if (texts !== undefined) request.texts = texts
    if (titles !== undefined) request.titles = titles
    if (targetLanguage !== undefined) request.targetLanguage = targetLanguage
    if (articles !== undefined) request.articles = articles
    const started = Date.now()
    const spec = this.parseSummaryRequest(request)
    if (signal !== undefined && signal.aborted) {
      throw new PocketTranslateError(CODES.CANCELLED, 'summary was cancelled before dispatch', { stage: 'admission' })
    }
    const deadline = started + this.config.timeoutMs
    /** @type {Array<{tldr: string, points: string[], why: string} | null>} */
    const output = new Array(spec.entries.length).fill(null)
    // Summaries run one at a time: the upstream route returns transport errors
    // when several long generations start together, and a caller that needs a
    // whole batch can split it into several calls instead.
    for (let index = 0; index < spec.entries.length; index++) {
      const entry = spec.entries[index]
      if (entry.text.trim().length === 0) continue
      const key = summaryCacheKey(entry.title, entry.text, PROMPT_VERSION, entry.body)
      const cached = this.summaryCache.get(key)
      if (cached !== undefined) {
        try {
          output[index] = JSON.parse(cached)
          this.counters.summaryCacheHits++
          continue
        } catch {
          // A corrupted cache entry is a miss; the model call below replaces it.
        }
      }
      try {
        output[index] = await this.callSummary(entry, spec.targetLanguage, deadline, signal)
        this.counters.summaryGenerated++
      } catch (error) {
        this.counters.summaryFailures++
        const facts = {
          index,
          code: error instanceof PocketTranslateError ? error.code : 'UNKNOWN',
          message: error instanceof Error ? error.message : String(error),
        }
        this.counters.lastSummaryError = facts
        this.logger?.warn?.(`summary failed for item ${index} (${facts.code}): ${facts.message}`)
      }
    }
    this.counters.lastSummaryMs = Date.now() - started
    return output
  }

  /** @param {unknown} request - wire request object. @returns {{entries: Array<{title: string, text: string}>, targetLanguage: string}} */
  parseSummaryRequest(request) {
    if (request === null || typeof request !== 'object' || Array.isArray(request)) {
      invalidRequest('request must be an object with texts')
    }
    const body = /** @type {Record<string, unknown>} */ (request)
    const unknown = Object.keys(body).filter(key => !SUMMARY_REQUEST_FIELDS.has(key))
    if (unknown.length > 0) {
      invalidRequest(`unknown request field(s): ${unknown.map(key => JSON.stringify(key)).join(', ')}`, {
        fields: unknown,
        allowed: [...SUMMARY_REQUEST_FIELDS],
      })
    }
    if (!Array.isArray(body.texts) || body.texts.length === 0) {
      invalidRequest('texts must be a non-empty array of strings')
    }
    if (!body.texts.every(entry => typeof entry === 'string')) {
      invalidRequest('texts must be a non-empty array of strings')
    }
    if (body.texts.length > this.config.maxTexts) {
      throw new PocketTranslateError(
        CODES.TOO_LONG,
        `texts has ${body.texts.length} entries but the limit is ${this.config.maxTexts}`,
        { stage: 'validate', limit: this.config.maxTexts, actual: body.texts.length, field: 'texts' },
      )
    }
    for (const text of body.texts) {
      if (text.length > this.config.maxTextChars) {
        throw new PocketTranslateError(
          CODES.TOO_LONG,
          `one text carries ${text.length} characters but the limit is ${this.config.maxTextChars}`,
          { stage: 'validate', limit: this.config.maxTextChars, actual: text.length, field: 'text' },
        )
      }
    }
    const totalChars = body.texts.reduce((total, entry) => total + entry.length, 0)
    if (totalChars > this.config.maxTotalChars) {
      throw new PocketTranslateError(
        CODES.TOO_LONG,
        `request carries ${totalChars} characters but the limit is ${this.config.maxTotalChars}`,
        { stage: 'validate', limit: this.config.maxTotalChars, actual: totalChars, field: 'total' },
      )
    }
    /** @type {string[]} */
    let titles
    if (body.titles === undefined) {
      titles = body.texts.map(() => '')
    } else {
      if (!Array.isArray(body.titles) || !body.titles.every(entry => typeof entry === 'string')) {
        invalidRequest('titles must be an array of strings when present')
      }
      if (body.titles.length > body.texts.length) {
        invalidRequest('titles must not have more entries than texts')
      }
      titles = body.texts.map((_, index) => body.titles[index] ?? '')
    }
    const bodies = this.articleTextsOf(body)
    const targetLanguage = body.targetLanguage === undefined
      ? this.config.defaultTargetLanguage
      : languageTag(body.targetLanguage, 'targetLanguage')
    return {
      entries: body.texts.map((text, index) => ({ title: titles[index], text, body: bodies[index] })),
      targetLanguage,
    }
  }

  /**
   * Read the optional parallel `articles` array.
   *
   * A missing entry or a missing `text` means "no full text for this item", so
   * the model generates the summary-only detail instead of failing the batch.
   * @param {Record<string, unknown>} body - wire request.
   * @returns {string[]} one body per text, `''` when absent.
   */
  articleTextsOf(body) {
    const textsLength = Array.isArray(body.texts) ? body.texts.length : 0
    if (body.articles === undefined) return new Array(textsLength).fill('')
    if (!Array.isArray(body.articles)) invalidRequest('articles must be an array of objects when present')
    if (body.articles.length > textsLength) invalidRequest('articles must not have more entries than texts')
    return body.texts.map((_, index) => {
      const entry = body.articles[index]
      if (entry === undefined || entry === null) return ''
      if (typeof entry !== 'object' || Array.isArray(entry)) invalidRequest('each article must be an object with an optional text')
      if (entry.text === undefined || entry.text === null) return ''
      if (typeof entry.text !== 'string') invalidRequest('article text must be a string when present')
      return entry.text
    })
  }

  async stats() {
    return {
      ...this.statsSnapshot(),
      summaryCache: this.summaryCache.stats(),
      config: this.configSnapshot(),
    }
  }

  /** @param {object} llm - candidate llm service. @returns {{available: boolean, reason?: string}} */
  availabilityOf(llm) {
    if (llm === undefined || llm === null || typeof llm.stream !== 'function') {
      return { available: false, reason: 'llm-service-missing' }
    }
    if (typeof llm.listProviders === 'function') {
      let rows
      try {
        rows = llm.listProviders()
      } catch {
        rows = undefined
      }
      if (Array.isArray(rows)) {
        const ids = rows.map(row => (typeof row === 'string' ? row : row?.id)).filter(id => typeof id === 'string')
        if (!ids.includes(this.config.provider)) {
          return { available: false, reason: `provider-not-registered:${this.config.provider}` }
        }
      }
    }
    return { available: true }
  }

  /**
   * One model request under the semaphore and the shared call deadline.
   *
   * Every model request funnels through here, so the deadline arithmetic, the
   * abort plumbing, the token counters and the failure codes cannot drift.
   * @param {{system: string, messages: ReadonlyArray<object>, operation: string, deadline: number, signal?: AbortSignal}} request - resolved prompt.
   * @returns {Promise<{text: string, usage?: object, finish?: string}>} the model answer.
   */
  async dispatchModel(request) {
    const { system, messages, operation, deadline, signal } = request
    const remaining = deadline - Date.now()
    if (remaining <= 0) {
      throw new PocketTranslateError(CODES.TIMEOUT, `${operation} deadline elapsed before dispatch`, {
        stage: 'deadline',
        timeoutMs: this.config.timeoutMs,
      })
    }
    const timeoutMs = Math.min(this.config.chunkTimeoutMs, remaining)
    const control = new AbortController()
    let timedOut = false
    const timer = setTimeout(() => {
      timedOut = true
      control.abort(new PocketTranslateError(CODES.TIMEOUT, `model request exceeded ${timeoutMs} ms`, {
        stage: 'deadline',
        timeoutMs,
      }))
    }, timeoutMs)
    timer.unref?.()
    const forward = () => control.abort(signal?.reason)
    if (signal !== undefined) {
      if (signal.aborted) forward()
      else signal.addEventListener('abort', forward, { once: true })
    }
    const release = await this.semaphore.acquire()
    const startedAt = Date.now()
    this.counters.modelCalls++
    try {
      const result = await runModel(this.ctx, {
        provider: this.config.provider,
        model: this.config.model,
        system,
        messages,
        maxOutputTokens: this.config.maxOutputTokens,
        signal: control.signal,
        operation,
      })
      this.counters.lastModelMs = Date.now() - startedAt
      this.recordUsage(result.usage)
      return result
    } catch (error) {
      if (error instanceof PocketTranslateError) throw error
      if (timedOut) {
        throw new PocketTranslateError(CODES.TIMEOUT, `model request exceeded ${timeoutMs} ms`, {
          stage: 'deadline',
          timeoutMs,
        })
      }
      if (signal !== undefined && signal.aborted) {
        throw new PocketTranslateError(CODES.CANCELLED, `${operation} was cancelled`, { stage: 'carrier' })
      }
      throw error
    } finally {
      clearTimeout(timer)
      if (signal !== undefined) signal.removeEventListener('abort', forward)
      release()
    }
  }

  /**
   * Accumulate one call's token usage into the counters.
   * @param {object | undefined} usage - provider usage record.
   * @returns {void}
   */
  recordUsage(usage) {
    if (usage === undefined || usage === null) return
    const record = /** @type {Record<string, unknown>} */ (usage)
    const input = numberOrZero(record.inputTokens)
    const cachedRead = numberOrZero(record.cacheReadTokens)
    const cachedWrite = numberOrZero(record.cacheWriteTokens)
    this.counters.promptTokens += input + cachedRead + cachedWrite
    this.counters.completionTokens += numberOrZero(record.outputTokens)
    this.counters.cacheReadTokens += cachedRead
    this.counters.cacheWriteTokens += cachedWrite
    this.counters.lastUsage = {
      inputTokens: input,
      outputTokens: numberOrZero(record.outputTokens),
      cacheReadTokens: cachedRead,
      cacheWriteTokens: cachedWrite,
    }
  }

  /**
   * One structured Chinese summary + detail dig, with exactly one parse retry.
   * @param {{title: string, text: string, body?: string}} entry - one source item.
   * @param {string} targetLanguage - resolved target language.
   * @param {number} deadline - epoch milliseconds for the whole call.
   * @param {AbortSignal | undefined} signal - caller cancellation.
   * @returns {Promise<{tldr: string, points: string[], why: string, detail: object | null}>} the summary.
   */
  async callSummary(entry, targetLanguage, deadline, signal) {
    const system = buildSummarySystemPrompt({ targetLanguage })
    const body = typeof entry.body === 'string' ? entry.body.slice(0, DETAIL_BODY_MAX) : ''
    const basis = body.length > 0 ? 'fullText' : 'summary'
    let lastError
    for (let attempt = 0; attempt < 2; attempt++) {
      this.counters.summaryCalls++
      const result = await this.dispatchModel({
        system,
        messages: buildSummaryMessages({ ...entry, body, repair: attempt > 0 }),
        operation: 'summary',
        deadline,
        signal,
      })
      try {
        // First attempt is strict (over-length or a missing detail is a failure
        // so the retry can ask for a usable answer); the retry clips at a
        // boundary and keeps the summary even when the detail stays unusable.
        const summary = parseSummary(result.text, {
          strict: attempt === 0,
          requireDetail: attempt === 0,
          basis,
        })
        this.summaryCache.set(
          summaryCacheKey(entry.title, entry.text, PROMPT_VERSION, body),
          JSON.stringify(summary),
        )
        return summary
      } catch (error) {
        if (!(error instanceof PocketTranslateError) || error.code !== CODES.SUMMARY_PARSE) throw error
        lastError = error
        if (attempt === 0) {
          this.logger?.warn?.(`summary answer was unusable, retrying once: ${error.message}`)
        }
      }
    }
    throw lastError
  }

  /** @returns {Record<string, unknown>} counters snapshot. */
  statsSnapshot() {
    return {
      modelCalls: this.counters.modelCalls,
      promptTokens: this.counters.promptTokens,
      completionTokens: this.counters.completionTokens,
      totalTokens: this.counters.promptTokens + this.counters.completionTokens,
      cacheReadTokens: this.counters.cacheReadTokens,
      cacheWriteTokens: this.counters.cacheWriteTokens,
      lastUsage: this.counters.lastUsage,
      lastModelMs: this.counters.lastModelMs,
      summaryCalls: this.counters.summaryCalls,
      summaryGenerated: this.counters.summaryGenerated,
      summaryCacheHits: this.counters.summaryCacheHits,
      summaryFailures: this.counters.summaryFailures,
      lastSummaryError: this.counters.lastSummaryError,
      lastSummaryMs: this.counters.lastSummaryMs,
      uptimeMs: Date.now() - this.startedAt,
    }
  }

  /** @returns {Record<string, unknown>} immutable config snapshot. */
  configSnapshot() {
    return { ...this.config }
  }
}

/**
 * The exported Remote surface of this service. Declared beside the class so the
 * wire contract and its implementation cannot drift; the offline test asserts
 * this exact list.
 */
markRemoteMethods(PocketTranslateService.prototype, [
  { method: 'limits' },
  { method: 'summarize' },
  { method: 'stats' },
])

/**
 * Validate one language tag.
 * @param {unknown} value - wire value.
 * @param {string} field - field name for diagnostics.
 * @param {boolean} [allowAuto] - whether `auto` is accepted.
 * @returns {string}
 */
function languageTag(value, field, allowAuto = false) {
  if (allowAuto && value === 'auto') return 'auto'
  if (typeof value !== 'string' || !LANGUAGE_TAG.test(value)) {
    invalidRequest(`${field} must be a BCP-47-style language tag${allowAuto ? ' or "auto"' : ''}`, { field })
  }
  return normalizeLanguageTag(value)
}

/** @param {unknown} value - usage field. @returns {number} */
function numberOrZero(value) {
  return typeof value === 'number' && Number.isFinite(value) ? value : 0
}

/**
 * Resolve `promise`, treating a stall as a failed probe.
 * @template T
 * @param {Promise<T>} promise - probe promise.
 * @param {number} timeoutMs - deadline.
 * @returns {Promise<T>}
 */
function withDeadline(promise, timeoutMs) {
  return new Promise((resolve, reject) => {
    const timer = setTimeout(() => reject(new Error('probe timed out')), timeoutMs)
    timer.unref?.()
    promise.then((value) => {
      clearTimeout(timer)
      resolve(value)
    }, (error) => {
      clearTimeout(timer)
      reject(error)
    })
  })
}
