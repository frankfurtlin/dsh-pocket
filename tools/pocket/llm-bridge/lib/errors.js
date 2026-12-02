/**
 * Failure vocabulary of the `pocketLlm` Remote namespace.
 *
 * The DSH Gateway and its Clients identify a Remote failure structurally —
 * `isDSHRemoteError === true` plus a string `code` — so a plain Error subclass
 * carrying those fields travels the wire with its code and details intact
 * (`{ code, message, details }` in `result.error`) without importing
 * `@deepseek-ai/dsh-typert-protocol`. `gateway/internal` is never produced for
 * these failures, which is what makes them diagnosable from a local script.
 */

/** Stable failure codes raised by this plugin. */
export const CODES = Object.freeze({
  /** The request object violated the documented shape. */
  INVALID_REQUEST: 'pocket-llm/invalid-request',
  /** Text exceeds a configured character or entry limit. */
  TOO_LONG: 'pocket-llm/too-long',
  /** No `llm` service, or the configured provider route is not registered. */
  LLM_UNAVAILABLE: 'pocket-llm/llm-unavailable',
  /** The per-call deadline elapsed. */
  TIMEOUT: 'pocket-llm/timeout',
  /** The caller's carrier signal aborted. */
  CANCELLED: 'pocket-llm/cancelled',
  /** The provider returned a terminal error finish (see `details.llmCode`). */
  MODEL_FAILED: 'pocket-llm/model-failed',
  /** The provider stopped at the output-token ceiling. */
  TRUNCATED: 'pocket-llm/truncated',
  /** The model produced no visible text. */
  EMPTY_OUTPUT: 'pocket-llm/empty-output',
  /** The model produced non-text blocks (for example a tool call). */
  NON_TEXT: 'pocket-llm/non-text-output',
  /** The stream ended without a terminal finish chunk. */
  INCOMPLETE: 'pocket-llm/incomplete-stream',
})

/**
 * One diagnosable failure of this Remote namespace.
 */
export class PocketLlmError extends Error {
  /**
   * @param {string} code - stable machine code from {@link CODES}.
   * @param {string} message - human-readable diagnostic carried across the wire.
   * @param {Record<string, unknown>} [details] - structured payload for retries and logs.
   */
  constructor(code, message, details = {}) {
    super(message)
    this.name = 'PocketLlmError'
    /** @type {string} */
    this.code = code
    /** @type {Record<string, unknown>} */
    this.details = details
    /** Structural marker consumed by the Gateway's `remoteErrorOf()`; never `instanceof`. */
    this.isDSHRemoteError = true
  }
}

/**
 * Read the provider-neutral failure facts out of a thrown `LlmError`, a
 * finish-chunk failure object, or any other thrown value.
 * @param {unknown} error - caught value.
 * @returns {{code: string, message: string, status?: number, requestId?: string}}
 */
export function llmFailureOf(error) {
  if (error !== null && typeof error === 'object') {
    const candidate = /** @type {{failure?: unknown, code?: unknown, message?: unknown, status?: unknown, requestId?: unknown}} */ (error)
    const failure = candidate.failure
    if (failure !== null && typeof failure === 'object') {
      const facts = /** @type {{code?: unknown, message?: unknown, status?: unknown, requestId?: unknown}} */ (failure)
      if (typeof facts.code === 'string') {
        return {
          code: facts.code,
          message: typeof facts.message === 'string' ? facts.message : facts.code,
          ...(typeof facts.status === 'number' ? { status: facts.status } : {}),
          ...(typeof facts.requestId === 'string' ? { requestId: facts.requestId } : {}),
        }
      }
    }
    if (typeof candidate.code === 'string') {
      return {
        code: candidate.code,
        message: typeof candidate.message === 'string' ? candidate.message : candidate.code,
        ...(typeof candidate.status === 'number' ? { status: candidate.status } : {}),
      }
    }
  }
  return { code: 'UNKNOWN', message: error instanceof Error ? error.message : String(error) }
}

/**
 * Wrap an arbitrary thrown value from the model path as a diagnosable failure.
 * @param {unknown} error - caught value.
 * @param {{stage: string, provider?: string, model?: string}} context - where it happened.
 * @returns {PocketLlmError}
 */
export function modelFailure(error, context) {
  if (error instanceof PocketLlmError) return error
  const facts = llmFailureOf(error)
  return new PocketLlmError(
    CODES.MODEL_FAILED,
    `model call failed (${facts.code}): ${facts.message}`,
    {
      stage: context.stage,
      ...(context.provider === undefined ? {} : { provider: context.provider }),
      ...(context.model === undefined ? {} : { model: context.model }),
      llmCode: facts.code,
      ...(facts.status === undefined ? {} : { status: facts.status }),
      ...(facts.requestId === undefined ? {} : { requestId: facts.requestId }),
    },
  )
}
