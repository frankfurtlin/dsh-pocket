/**
 * dsh-pocket-llm — generic Host-only LLM bridge.
 *
 * Registers one Cordis service, `pocketLlm`, and exports it as a Typert Remote
 * namespace:
 *
 *   POST /api/pocketLlm/info     → availability, route, limits, call counters
 *   POST /api/pocketLlm/complete { args: { system, messages, maxOutputTokens? } }
 *
 * Every call is one independent model request through the Host `llm` service on
 * the profile's configured route: no Session, no Agent history, no tools.
 * Prompting, JSON parsing and content validation belong to the caller; this
 * package only owns the credentials/route and the wire envelope.
 *
 * The package deliberately has no runtime imports: a profile plugin is linked
 * into `<profile>/node_modules` while Node resolves its bare imports from the
 * plugin's own directory, so `lib/remote.js` writes the small, versioned Typert
 * protocol contracts directly instead of importing them.
 */

import { normalizeConfig } from './lib/config.js'
import { bindTypertRemote } from './lib/remote.js'
import { PocketLlmService } from './lib/service.js'

/** Cordis service key and Typert Remote namespace. */
export const SERVICE_KEY = 'pocketLlm'

/** Package identity reported by `info()`. */
export const VERSION = '2.0.0'

/**
 * Resolve the Cordis logger without requiring the `logger` service.
 * @param {import('@deepseek-ai/cordis').Context} ctx - plugin Context.
 * @returns {{info: Function, warn: Function, error: Function}}
 */
function loggerOf(ctx) {
  try {
    const factory = ctx.get('logger', false)
    if (typeof factory === 'function') return factory('pocket-llm')
  } catch {
    // Fall through to the console: a missing logger must not break activation.
  }
  return {
    info: (...args) => console.log('[pocket-llm]', ...args),
    warn: (...args) => console.warn('[pocket-llm]', ...args),
    error: (...args) => console.error('[pocket-llm]', ...args),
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
  const service = new PocketLlmService(ctx, settings, { version: VERSION, logger })
  bindTypertRemote(service, SERVICE_KEY)
  ctx.provide(SERVICE_KEY, service)
  logger.info(
    `Remote namespace "${SERVICE_KEY}" ready ` +
    `(provider=${settings.provider} model=${settings.model} maxOutputTokens=${settings.maxOutputTokens} ` +
    `timeoutMs=${settings.timeoutMs} maxMessages=${settings.maxMessages})`,
  )
}
