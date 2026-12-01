/**
 * dsh-pocket-translate — Host plugin.
 *
 * Registers one Cordis service, `pocketTranslate`, and exports it as a Typert
 * Remote namespace:
 *
 *   POST /api/pocketTranslate/limits    → availability and configured limits
 *   POST /api/pocketTranslate/summarize { args: { texts, titles?, targetLanguage?, articles? } }
 *   POST /api/pocketTranslate/stats     → cache and token counters
 *
 * Every summary is one independent model request through the Host `llm`
 * service on the configured route (`opencode-go` / `qwen4-max` by default):
 * no Session, no Agent history, no tools, no retries that could double-bill.
 *
 * The package deliberately has no runtime imports: a profile plugin is linked
 * into `<profile>/node_modules` while Node resolves its bare imports from the
 * plugin's own directory, so `lib/remote.js` writes the two small, versioned
 * Typert protocol contracts directly instead of importing them.
 */

import { normalizeConfig } from './lib/config.js'
import { bindTypertRemote } from './lib/remote.js'
import { PocketTranslateService } from './lib/service.js'

/** Cordis service key and Typert Remote namespace. */
export const SERVICE_KEY = 'pocketTranslate'

/** Package identity reported by `limits()`. */
export const VERSION = '1.2.0'

/**
 * Resolve the Cordis logger without requiring the `logger` service.
 * @param {import('@deepseek-ai/cordis').Context} ctx - plugin Context.
 * @returns {{info: Function, warn: Function, error: Function}}
 */
function loggerOf(ctx) {
  try {
    const factory = ctx.get('logger', false)
    if (typeof factory === 'function') return factory('pocket-translate')
  } catch {
    // Fall through to the console: a missing logger must not break activation.
  }
  return {
    info: (...args) => console.log('[pocket-translate]', ...args),
    warn: (...args) => console.warn('[pocket-translate]', ...args),
    error: (...args) => console.error('[pocket-translate]', ...args),
  }
}

/**
 * Mount the plugin.
 * @param {import('@deepseek-ai/cordis').Context} ctx - plugin Context.
 * @param {unknown} config - the Loader row's `config`.
 * @returns {void}
 */
export function apply(ctx, config) {
  const logger = loggerOf(ctx)
  let settings
  try {
    settings = normalizeConfig(config)
  } catch (error) {
    logger.error('invalid config; the Remote namespace stays unavailable:', error instanceof Error ? error.message : error)
    throw error
  }
  const service = new PocketTranslateService(ctx, settings, { version: VERSION, logger })
  bindTypertRemote(service, SERVICE_KEY)
  ctx.provide(SERVICE_KEY, service)
  logger.info(
    `Remote namespace "${SERVICE_KEY}" ready ` +
    `(provider=${settings.provider} model=${settings.model} maxTextChars=${settings.maxTextChars} ` +
    `timeoutMs=${settings.timeoutMs} cache=${settings.cacheMaxEntries} entries)`,
  )
}
