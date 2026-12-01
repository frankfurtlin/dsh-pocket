/**
 * One-shot model calls behind `summarize`.
 *
 * Every call is independent of every Agent and Session: no conversation
 * history, no tools, no system prompt from the Agent, no Session write. It goes
 * through the Host `llm` service exactly like other auxiliary producers
 * (`dsh-experimental-translator`, `dsh-kb`): resolve a call with
 * `prepareCall()`, then dispatch it once with `call.stream()`.
 *
 * `sessionId` is model-hidden transport metadata stamped with one process-wide
 * pseudo id; the `opencode-go` route needs a stable session header to route
 * requests, and this is not a DSH Session (nothing is persisted under it).
 * @module dsh-pocket-translate/llm
 */

import { randomUUID } from 'node:crypto'
import { CODES, PocketTranslateError, modelFailure } from './errors.js'

/** Stable, non-Session identity for provider-side request routing. */
export const PSEUDO_SESSION_ID = randomUUID()

function isTimeoutAbort(signal) {
  const reason = signal.reason
  return reason instanceof PocketTranslateError && reason.code === CODES.TIMEOUT
}

/**
 * Dispatch one prompt to the configured model route and collect its text.
 *
 * This is the only place that talks to `ctx.llm`; `summarize` builds a system
 * prompt plus one user message and hands the pair here, so a failure code or a
 * stream guard lives in exactly one place.
 * @param {import('@deepseek-ai/cordis').Context} ctx - plugin Context holding `llm` access.
 * @param {object} options - resolved request.
 * @param {string} options.provider - provider route.
 * @param {string} options.model - exact model id.
 * @param {string} options.system - system instruction.
 * @param {ReadonlyArray<object>} options.messages - user messages (already wire-shaped).
 * @param {number} options.maxOutputTokens - output-token ceiling.
 * @param {AbortSignal} options.signal - deadline and caller cancellation.
 * @param {string} [options.operation] - operation name (`summary`), for diagnostics only.
 * @returns {Promise<{text: string, usage?: object, finish?: string}>}
 */
export async function runModel(ctx, options) {
  const { provider, model, system, messages, maxOutputTokens, signal } = options
  const operation = options.operation ?? 'summary'
  const llm = ctx.get('llm', false)
  if (llm === undefined || llm === null || typeof llm.stream !== 'function') {
    throw new PocketTranslateError(
      CODES.LLM_UNAVAILABLE,
      'the DSH llm service is not mounted in this profile',
      { stage: 'lookup', provider, model, operation },
    )
  }

  const controls = { provider, model, maxTokens: maxOutputTokens }

  /** @type {{config: object, stream?: (options: object) => AsyncIterable<object>} | undefined} */
  let prepared
  if (typeof llm.prepareCall === 'function') {
    try {
      prepared = await llm.prepareCall(controls, signal)
    } catch (error) {
      throw modelFailure(error, { stage: 'prepare', provider, model })
    }
  }
  const request = {
    ...(prepared === undefined ? controls : prepared.config),
    system,
    messages,
    sessionId: PSEUDO_SESSION_ID,
    signal,
  }

  let output = ''
  /** @type {object | undefined} */
  let usage
  /** @type {{kind: string, failure?: object} | undefined} */
  let finish
  try {
    const stream = prepared !== undefined && typeof prepared.stream === 'function'
      ? prepared.stream(request)
      : llm.stream(request)
    for await (const chunk of stream) {
      if (chunk === null || typeof chunk !== 'object') continue
      switch (chunk.type) {
        case 'text-delta':
          if (typeof chunk.text === 'string') output += chunk.text
          break
        case 'block-start':
          if (chunk.blockType !== 'text') {
            throw new PocketTranslateError(
              CODES.NON_TEXT,
              `model started a non-text block (${String(chunk.blockType)})`,
              { stage: 'stream', blockType: chunk.blockType },
            )
          }
          break
        case 'block-end':
          if (chunk.block !== null && typeof chunk.block === 'object' && chunk.block.type !== 'text') {
            throw new PocketTranslateError(
              CODES.NON_TEXT,
              `model produced a non-text block (${String(chunk.block.type)})`,
              { stage: 'stream', blockType: chunk.block.type },
            )
          }
          break
        case 'tool-call-delta':
          throw new PocketTranslateError(
            CODES.NON_TEXT,
            'model attempted a tool call although no tools were offered',
            { stage: 'stream' },
          )
        case 'reasoning-delta':
          // Thinking deltas are not the answer; keep reading for text.
          break
        case 'usage':
          if (chunk.usage !== null && typeof chunk.usage === 'object') usage = chunk.usage
          break
        case 'finish':
          finish = chunk.reason
          break
        default:
          break
      }
    }
  } catch (error) {
    if (error instanceof PocketTranslateError) throw error
    if (signal.aborted) {
      throw new PocketTranslateError(
        isTimeoutAbort(signal) ? CODES.TIMEOUT : CODES.CANCELLED,
        isTimeoutAbort(signal) ? `${operation} deadline elapsed` : `${operation} was cancelled`,
        { stage: 'stream', ...(isTimeoutAbort(signal) ? {} : { reason: String(signal.reason) }) },
      )
    }
    throw modelFailure(error, { stage: 'stream', provider, model })
  }

  if (finish === undefined) {
    throw new PocketTranslateError(
      CODES.INCOMPLETE,
      'model stream ended without a terminal finish chunk',
      { stage: 'stream', provider, model },
    )
  }
  if (finish.kind === 'error') {
    const failure = finish.failure !== null && typeof finish.failure === 'object' ? finish.failure : {}
    throw new PocketTranslateError(
      CODES.MODEL_FAILED,
      `model call failed (${String(failure.code ?? 'ERROR')}): ${String(failure.message ?? 'no diagnostic')}`,
      {
        stage: 'model',
        provider,
        model,
        llmCode: failure.code ?? 'ERROR',
        ...(typeof failure.status === 'number' ? { status: failure.status } : {}),
      },
    )
  }
  if (finish.kind === 'aborted') {
    throw new PocketTranslateError(
      isTimeoutAbort(signal) ? CODES.TIMEOUT : CODES.CANCELLED,
      isTimeoutAbort(signal) ? `${operation} deadline elapsed` : `${operation} was cancelled`,
      { stage: 'model', provider, model },
    )
  }
  if (finish.kind === 'max-tokens') {
    throw new PocketTranslateError(
      CODES.TRUNCATED,
      `model hit the ${maxOutputTokens}-token output ceiling before finishing`,
      { stage: 'model', provider, model, maxOutputTokens, partialChars: output.length },
    )
  }
  if (finish.kind !== 'stop') {
    throw new PocketTranslateError(
      CODES.INCOMPLETE,
      `model finished for an unexpected reason: ${String(finish.kind)}`,
      { stage: 'model', provider, model, finish: String(finish.kind) },
    )
  }
  const trimmed = output.trim()
  if (trimmed.length === 0) {
    throw new PocketTranslateError(
      CODES.EMPTY_OUTPUT,
      'model returned no visible text',
      { stage: 'model', provider, model },
    )
  }
  return { text: trimmed, usage, finish: finish.kind }
}
