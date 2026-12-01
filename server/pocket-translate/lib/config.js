/**
 * Configuration normalization.
 *
 * The row's `config` is validated here instead of through an exported
 * schemastery `Config`: a linked profile plugin cannot resolve
 * `@deepseek-ai/schemastery`, and every field below has a documented default, so
 * an unknown or mistyped field is reported instead of silently defaulting.
 * @module dsh-pocket-translate/config
 */

/** Model fixed for this plugin; the phone app cannot select another one. */
export const DEFAULT_MODEL = 'qwen4-max'

/** Provider route fixed for this plugin (the profile's `llm-pi-ai` route). */
export const DEFAULT_PROVIDER = 'opencode-go'

/**
 * @typedef {object} PocketTranslateConfig
 * @property {string} provider - `llm` provider route id.
 * @property {string} model - exact model id on that route.
 * @property {number} maxTextChars - per-entry text ceiling, in UTF-16 code units.
 * @property {number} maxTexts - maximum entries in one `texts` array.
 * @property {number} maxTotalChars - maximum characters across one call.
 * @property {number} timeoutMs - deadline for one whole Remote call.
 * @property {number} chunkTimeoutMs - deadline for one model request.
 * @property {number} maxOutputTokens - requested output-token cap per model request.
 * @property {number} maxConcurrent - concurrent model requests for this plugin.
 * @property {number} cacheMaxEntries - cache entry ceiling.
 * @property {number} cacheMaxChars - cache character ceiling (key + value).
 * @property {number} cacheTtlMs - cache entry lifetime.
 * @property {string} defaultTargetLanguage - target used when the request omits it.
 */

/** Numeric bounds for the row's config; every field has a default. */
const NUMERIC_FIELDS = {
  maxTextChars: { min: 100, max: 20000 },
  maxTexts: { min: 1, max: 256 },
  maxTotalChars: { min: 100, max: 400000 },
  timeoutMs: { min: 1000, max: 600000 },
  chunkTimeoutMs: { min: 1000, max: 300000 },
  maxOutputTokens: { min: 16, max: 128000 },
  maxConcurrent: { min: 1, max: 16 },
  cacheMaxEntries: { min: 0, max: 100000 },
  cacheMaxChars: { min: 0, max: 100000000 },
  cacheTtlMs: { min: 0, max: 86400000 * 30 },
}

/** Defaults documented in README.md and returned by `limits`. */
export const DEFAULTS = Object.freeze({
  provider: DEFAULT_PROVIDER,
  model: DEFAULT_MODEL,
  maxTextChars: 4000,
  maxTexts: 32,
  maxTotalChars: 40000,
  timeoutMs: 60000,
  chunkTimeoutMs: 45000,
  maxOutputTokens: 4096,
  maxConcurrent: 3,
  cacheMaxEntries: 512,
  cacheMaxChars: 4000000,
  cacheTtlMs: 6 * 60 * 60 * 1000,
  defaultTargetLanguage: 'zh',
})

/** Fields a row may set. */
const ALLOWED = new Set([...Object.keys(NUMERIC_FIELDS), 'provider', 'model', 'defaultTargetLanguage'])

/**
 * Normalize one Loader row's config.
 * @param {unknown} raw - the row's `config` value.
 * @returns {PocketTranslateConfig} frozen, validated configuration.
 * @throws {TypeError} when a field is unknown or out of range.
 */
export function normalizeConfig(raw) {
  const input = raw === undefined || raw === null ? {} : raw
  if (typeof input !== 'object' || Array.isArray(input)) {
    throw new TypeError('pocket-translate: config must be an object')
  }
  const unknown = Object.keys(input).filter(key => !ALLOWED.has(key))
  if (unknown.length > 0) {
    throw new TypeError(`pocket-translate: unknown config field(s) ${unknown.map(key => JSON.stringify(key)).join(', ')}`)
  }
  /** @type {Record<string, unknown>} */
  const config = { ...DEFAULTS }
  for (const key of ['provider', 'model']) {
    const value = input[key]
    if (value === undefined) continue
    if (typeof value !== 'string' || value.length === 0) {
      throw new TypeError(`pocket-translate: config ${key} must be a non-empty string`)
    }
    config[key] = value
  }
  const target = input.defaultTargetLanguage
  if (target !== undefined) {
    if (typeof target !== 'string' || !LANGUAGE_TAG.test(target)) {
      throw new TypeError('pocket-translate: config defaultTargetLanguage must be a BCP-47-style language tag')
    }
    config.defaultTargetLanguage = target
  }
  for (const [key, bounds] of Object.entries(NUMERIC_FIELDS)) {
    const value = input[key]
    if (value === undefined) continue
    if (typeof value !== 'number' || !Number.isInteger(value) || value < bounds.min || value > bounds.max) {
      throw new TypeError(`pocket-translate: config ${key} must be an integer from ${bounds.min} through ${bounds.max}`)
    }
    config[key] = value
  }
  if (config.chunkTimeoutMs > config.timeoutMs) {
    throw new TypeError('pocket-translate: config chunkTimeoutMs must not exceed timeoutMs')
  }
  if (config.maxTextChars > config.maxTotalChars) {
    throw new TypeError('pocket-translate: config maxTextChars must not exceed maxTotalChars')
  }
  return Object.freeze(config)
}

/** Accepts `en`, `zh`, `zh-Hans`, `pt-BR`, `zh_Hant` (normalized to `-`). */
export const LANGUAGE_TAG = /^[A-Za-z]{2,8}(?:[-_][A-Za-z0-9]{1,8}){0,3}$/

/**
 * Normalize a language tag to the `ll`/`ll-CC` spelling the prompt uses.
 * @param {string} tag - validated language tag.
 * @returns {string}
 */
export function normalizeLanguageTag(tag) {
  return tag.replaceAll('_', '-')
}
