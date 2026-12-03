/**
 * Configuration normalization.
 *
 * The row's `config` is validated here instead of through an exported
 * schemastery `Config`: a linked profile plugin cannot resolve
 * `@deepseek-ai/schemastery`, and every field below has a documented default, so
 * an unknown or mistyped field is reported instead of silently defaulting.
 * @module dsh-pocket-llm/config
 */

/** Default provider route (the profile's `llm-pi-ai` route). */
export const DEFAULT_PROVIDER = 'gw'

/** Default exact model id on that route. */
export const DEFAULT_MODEL = 'deepseek-v4.1-flash'

/**
 * @typedef {object} PocketLlmConfig
 * @property {string} provider - `llm` provider route id.
 * @property {string} model - exact model id on that route.
 * @property {number} maxOutputTokens - default output-token cap per request.
 * @property {number} timeoutMs - deadline for one whole Remote call.
 * @property {number} chunkTimeoutMs - deadline for one model request.
 * @property {number} maxConcurrent - concurrent model requests for this plugin.
 * @property {number} maxMessages - maximum messages in one request.
 * @property {number} maxChars - per-field character ceiling.
 * @property {number} maxTotalChars - ceiling across system + messages.
 */

/** Numeric bounds for the row's config; every field has a default. */
const NUMERIC_FIELDS = {
  maxOutputTokens: { min: 16, max: 128000 },
  timeoutMs: { min: 1000, max: 600000 },
  chunkTimeoutMs: { min: 1000, max: 300000 },
  maxConcurrent: { min: 1, max: 16 },
  maxMessages: { min: 1, max: 64 },
  maxChars: { min: 100, max: 100000 },
  maxTotalChars: { min: 100, max: 400000 },
}

/** Defaults documented in README.md and returned by `info`. */
export const DEFAULTS = Object.freeze({
  provider: DEFAULT_PROVIDER,
  model: DEFAULT_MODEL,
  maxOutputTokens: 4096,
  timeoutMs: 120000,
  chunkTimeoutMs: 90000,
  maxConcurrent: 3,
  maxMessages: 16,
  maxChars: 20000,
  maxTotalChars: 60000,
})

/** Fields a row may set. */
const ALLOWED = new Set([...Object.keys(NUMERIC_FIELDS), 'provider', 'model'])

/**
 * Normalize one Loader row's config.
 * @param {unknown} raw - the row's `config` value.
 * @returns {PocketLlmConfig} frozen, validated configuration.
 * @throws {TypeError} when a field is unknown or out of range.
 */
export function normalizeConfig(raw) {
  const input = raw === undefined || raw === null ? {} : raw
  if (typeof input !== 'object' || Array.isArray(input)) {
    throw new TypeError('pocket-llm: config must be an object')
  }
  const unknown = Object.keys(input).filter(key => !ALLOWED.has(key))
  if (unknown.length > 0) {
    throw new TypeError(`pocket-llm: unknown config field(s) ${unknown.map(key => JSON.stringify(key)).join(', ')}`)
  }
  /** @type {Record<string, unknown>} */
  const config = { ...DEFAULTS }
  for (const key of ['provider', 'model']) {
    const value = input[key]
    if (value === undefined) continue
    if (typeof value !== 'string' || value.length === 0) {
      throw new TypeError(`pocket-llm: config ${key} must be a non-empty string`)
    }
    config[key] = value
  }
  for (const [key, bounds] of Object.entries(NUMERIC_FIELDS)) {
    const value = input[key]
    if (value === undefined) continue
    if (typeof value !== 'number' || !Number.isInteger(value) || value < bounds.min || value > bounds.max) {
      throw new TypeError(`pocket-llm: config ${key} must be an integer from ${bounds.min} through ${bounds.max}`)
    }
    config[key] = value
  }
  if (config.chunkTimeoutMs > config.timeoutMs) {
    throw new TypeError('pocket-llm: config chunkTimeoutMs must not exceed timeoutMs')
  }
  if (config.maxChars > config.maxTotalChars) {
    throw new TypeError('pocket-llm: config maxChars must not exceed maxTotalChars')
  }
  return Object.freeze(config)
}
