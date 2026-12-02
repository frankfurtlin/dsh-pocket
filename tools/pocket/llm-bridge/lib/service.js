/**
 * The `pocketLlm` service: request validation, the bounded one-shot model
 * pipeline and the counters reported by `info`.
 *
 * It deliberately owns no prompt, no JSON schema and no answer cache: callers
 * send a system instruction plus messages and receive the raw text. That keeps
 * content changes out of the Host process (no plugin restart), and keeps the
 * bridge stable across callers.
 * @module dsh-pocket-llm/service
 */

import { CODES, PocketLlmError } from './errors.js'
import { runModel } from './llm.js'
import { markRemoteMethods } from './remote.js'

/** Roles a caller may put in `messages`; the system instruction has its own field. */
const ROLES = new Set(['user', 'assistant'])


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

export class PocketLlmService {
  /**
   * @param {import('@deepseek-ai/cordis').Context} ctx - plugin Context.
   * @param {import('./config.js').PocketLlmConfig} config - normalized row config.
   * @param {{version?: string, logger?: {info?: Function, warn?: Function, error?: Function}}} [meta] - identity and logger.
   */
  constructor(ctx, config, meta = {}) {
    this.ctx = ctx
    this.config = config
    this.meta = meta
    this.logger = meta.logger
    this.semaphore = new Semaphore(config.maxConcurrent)
    this.startedAt = Date.now()
    this.counters = {
      modelCalls: 0,
      promptTokens: 0,
      completionTokens: 0,
      lastModelMs: 0,
      lastUsage: null,
      lastError: null,
      lastCallAt: null,
    }
  }

  /**
   * Availability, route and limits of this bridge.
   * @returns {Promise<Record<string, unknown>>} snapshot.
   */
  async info() {
    const availability = this.availabilityOf(this.ctx.get('llm', false))
    return {
      available: availability.available,
      ...(availability.reason === undefined ? {} : { reason: availability.reason }),
      provider: this.config.provider,
      model: this.config.model,
      maxOutputTokens: this.config.maxOutputTokens,
      timeoutMs: this.config.timeoutMs,
      chunkTimeoutMs: this.config.chunkTimeoutMs,
      maxConcurrent: this.config.maxConcurrent,
      maxMessages: this.config.maxMessages,
      maxChars: this.config.maxChars,
      maxTotalChars: this.config.maxTotalChars,
      version: this.meta.version ?? 'unknown',
      uptimeMs: Date.now() - this.startedAt,
      stats: { ...this.counters },
    }
  }

  /**
   * One model call: a system instruction plus user/assistant messages in, text out.
   * @param {unknown} system - optional system instruction.
   * @param {unknown} messages - user/assistant messages.
   * @param {unknown} maxOutputTokens - optional output-token ceiling.
   * @param {AbortSignal} [signal] - carrier cancellation.
   * @returns {Promise<{text: string, usage: object | null, finish: string}>} the answer.
   */
  async complete(system, messages, maxOutputTokens, signal) {
    const request = this.parseRequest(system, messages, maxOutputTokens)
    const deadline = Date.now() + this.config.timeoutMs
    return this.dispatch(request, deadline, signal)
  }

  /**
   * Validate the wire request into one provider request.
   * @param {unknown} system - optional system instruction.
   * @param {unknown} messages - user/assistant messages.
   * @param {unknown} maxOutputTokens - optional output-token ceiling.
   * @returns {{system: string | undefined, messages: Array<object>, maxOutputTokens: number}} normalized request.
   */
  parseRequest(system, messages, maxOutputTokens) {
    if (system !== undefined && system !== null && typeof system !== 'string') {
      throw invalidRequest('system must be a string', { field: 'system' })
    }
    const instruction = typeof system === 'string' ? system.trim() : ''
    if (instruction.length > this.config.maxChars) {
      throw new PocketLlmError(
        CODES.TOO_LONG,
        `system has ${instruction.length} characters; the limit is ${this.config.maxChars}`,
        { field: 'system', chars: instruction.length },
      )
    }
    if (!Array.isArray(messages)) throw invalidRequest('messages must be an array', { field: 'messages' })
    if (messages.length === 0) throw invalidRequest('messages must not be empty', { field: 'messages' })
    if (messages.length > this.config.maxMessages) {
      throw new PocketLlmError(
        CODES.TOO_LONG,
        `messages has ${messages.length} entries; the limit is ${this.config.maxMessages}`,
        { field: 'messages', count: messages.length },
      )
    }
    let totalChars = instruction.length
    const normalized = messages.map((entry, index) => {
      if (entry === null || typeof entry !== 'object' || Array.isArray(entry)) {
        throw invalidRequest(`messages[${index}] must be an object`, { field: `messages[${index}]` })
      }
      const role = /** @type {{role?: unknown}} */ (entry).role
      if (typeof role !== 'string' || !ROLES.has(role)) {
        throw invalidRequest(`messages[${index}].role must be "user" or "assistant"`, { field: `messages[${index}].role` })
      }
      const content = this.normalizeContent(/** @type {{content?: unknown}} */ (entry).content, index)
      totalChars += content.reduce((sum, block) => sum + block.text.length, 0)
      return { role, content }
    })
    if (totalChars > this.config.maxTotalChars) {
      throw new PocketLlmError(
        CODES.TOO_LONG,
        `request has ${totalChars} characters; the limit is ${this.config.maxTotalChars}`,
        { field: 'request', chars: totalChars },
      )
    }
    let ceiling = this.config.maxOutputTokens
    if (maxOutputTokens !== undefined && maxOutputTokens !== null) {
      if (!Number.isInteger(maxOutputTokens) || maxOutputTokens < 16 || maxOutputTokens > 128000) {
        throw invalidRequest('maxOutputTokens must be an integer from 16 through 128000', { field: 'maxOutputTokens' })
      }
      ceiling = maxOutputTokens
    }
    return {
      system: instruction.length > 0 ? instruction : undefined,
      messages: normalized,
      maxOutputTokens: ceiling,
    }
  }

  /**
   * Normalize one message's content to text blocks.
   * @param {unknown} content - string or array of `{type:'text', text}` blocks.
   * @param {number} index - message index for diagnostics.
   * @returns {Array<{type: 'text', text: string}>} wire-shaped blocks.
   */
  normalizeContent(content, index) {
    const field = `messages[${index}].content`
    if (typeof content === 'string') {
      if (content.trim().length === 0) throw invalidRequest(`${field} must not be empty`, { field })
      if (content.length > this.config.maxChars) {
        throw new PocketLlmError(CODES.TOO_LONG, `${field} has ${content.length} characters; the limit is ${this.config.maxChars}`, {
          field,
          chars: content.length,
        })
      }
      return [{ type: 'text', text: content }]
    }
    if (!Array.isArray(content) || content.length === 0) {
      throw invalidRequest(`${field} must be a string or a non-empty array of text blocks`, { field })
    }
    return content.map((block, blockIndex) => {
      if (block === null || typeof block !== 'object' || Array.isArray(block)) {
        throw invalidRequest(`${field}[${blockIndex}] must be a text block`, { field: `${field}[${blockIndex}]` })
      }
      const candidate = /** @type {{type?: unknown, text?: unknown}} */ (block)
      if (candidate.type !== 'text' || typeof candidate.text !== 'string') {
        throw invalidRequest(`${field}[${blockIndex}] must be {"type":"text","text":string}`, { field: `${field}[${blockIndex}]` })
      }
      if (candidate.text.length === 0) {
        throw invalidRequest(`${field}[${blockIndex}].text must not be empty`, { field: `${field}[${blockIndex}].text` })
      }
      if (candidate.text.length > this.config.maxChars) {
        throw new PocketLlmError(
          CODES.TOO_LONG,
          `${field}[${blockIndex}].text has ${candidate.text.length} characters; the limit is ${this.config.maxChars}`,
          { field: `${field}[${blockIndex}].text`, chars: candidate.text.length },
        )
      }
      return { type: 'text', text: candidate.text }
    })
  }

  /**
   * Explain whether the configured route can serve requests.
   * @param {unknown} llm - the `llm` service, when mounted.
   * @returns {{available: boolean, reason?: string}} availability.
   */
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
   * @param {{system: string | undefined, messages: Array<object>, maxOutputTokens: number}} request - normalized request.
   * @param {number} deadline - epoch milliseconds for the whole call.
   * @param {AbortSignal | undefined} signal - caller cancellation.
   * @returns {Promise<{text: string, usage: object | null, finish: string}>} the answer.
   */
  async dispatch(request, deadline, signal) {
    const remaining = deadline - Date.now()
    if (remaining <= 0) {
      throw new PocketLlmError(CODES.TIMEOUT, 'complete deadline elapsed before dispatch', {
        stage: 'deadline',
        timeoutMs: this.config.timeoutMs,
      })
    }
    const timeoutMs = Math.min(this.config.chunkTimeoutMs, remaining)
    const control = new AbortController()
    let timedOut = false
    const timer = setTimeout(() => {
      timedOut = true
      control.abort(new PocketLlmError(CODES.TIMEOUT, `model request exceeded ${timeoutMs} ms`, {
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
    this.counters.lastCallAt = new Date().toISOString()
    try {
      const result = await runModel(this.ctx, {
        provider: this.config.provider,
        model: this.config.model,
        system: request.system,
        messages: request.messages,
        maxOutputTokens: request.maxOutputTokens,
        signal: control.signal,
        operation: 'complete',
      })
      this.counters.lastModelMs = Date.now() - startedAt
      this.counters.lastError = null
      this.recordUsage(result.usage)
      return { text: result.text, usage: result.usage ?? null, finish: result.finish }
    } catch (error) {
      this.counters.lastError = error instanceof PocketLlmError
        ? { code: error.code, message: error.message }
        : { code: 'UNKNOWN', message: error instanceof Error ? error.message : String(error) }
      if (error instanceof PocketLlmError) throw error
      if (timedOut) {
        throw new PocketLlmError(CODES.TIMEOUT, `model request exceeded ${timeoutMs} ms`, {
          stage: 'deadline',
          timeoutMs,
        })
      }
      if (signal !== undefined && signal.aborted) {
        throw new PocketLlmError(CODES.CANCELLED, 'complete was cancelled', { stage: 'carrier' })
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
    this.counters.lastUsage = {
      inputTokens: input,
      outputTokens: numberOrZero(record.outputTokens),
      cacheReadTokens: cachedRead,
      cacheWriteTokens: cachedWrite,
    }
  }
}

markRemoteMethods(PocketLlmService.prototype, [{ method: 'info' }, { method: 'complete' }])

/**
 * Build a request-shape failure.
 * @param {string} message - diagnostic.
 * @param {Record<string, unknown>} [details] - structured facts.
 * @returns {PocketLlmError}
 */
function invalidRequest(message, details = {}) {
  return new PocketLlmError(CODES.INVALID_REQUEST, message, { stage: 'request', ...details })
}

/** @param {unknown} value - usage field. @returns {number} */
function numberOrZero(value) {
  return typeof value === 'number' && Number.isFinite(value) ? value : 0
}
