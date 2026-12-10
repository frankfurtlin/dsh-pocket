/**
 * Offline unit tests for the bridge layers (no DSH, no model, no network):
 * config validation, request validation, the model pipeline, error mapping and
 * the Typert marker shape. Run with `node --test test/unit.test.mjs`.
 */

import assert from 'node:assert/strict'
import { test } from 'node:test'
import { DEFAULTS, normalizeConfig } from '../lib/config.js'
import { CODES, PocketLlmError, llmFailureOf, modelFailure } from '../lib/errors.js'
import { REMOTE_METHOD_DESCRIPTOR, bindTypertRemote, markRemoteMethods, remoteEndpointsOf } from '../lib/remote.js'
import { PocketLlmService } from '../lib/service.js'

test('config: defaults, overrides and unknown fields', () => {
  assert.equal(normalizeConfig(undefined).provider, 'gw')
  assert.equal(normalizeConfig(undefined).model, 'deepseek-v4.1-flash')
  assert.equal(normalizeConfig(undefined).maxOutputTokens, 4096)
  const custom = normalizeConfig({ model: 'other-model', maxOutputTokens: 2048, chunkTimeoutMs: 5000, timeoutMs: 20000 })
  assert.equal(custom.model, 'other-model')
  assert.equal(custom.maxOutputTokens, 2048)
  assert.throws(() => normalizeConfig({ nope: 1 }), /unknown config field/)
  assert.throws(() => normalizeConfig({ maxMessages: 0 }), /integer from 1/)
  assert.throws(() => normalizeConfig({ chunkTimeoutMs: 90000, timeoutMs: 10000 }), /must not exceed/)
})

test('errors: RemoteError-compatible shape and provider failure mapping', () => {
  const error = new PocketLlmError(CODES.TIMEOUT, 'late', { timeoutMs: 5 })
  assert.equal(error.isDSHRemoteError, true)
  assert.equal(error.code, 'pocket-llm/timeout')
  assert.deepEqual(error.details, { timeoutMs: 5 })
  const llmError = Object.assign(new Error('no key'), { code: 'MISSING_CREDENTIAL', status: 401 })
  assert.deepEqual(llmFailureOf(llmError), { code: 'MISSING_CREDENTIAL', message: 'no key', status: 401 })
  const mapped = modelFailure(llmError, { stage: 'prepare', provider: 'p', model: 'm' })
  assert.equal(mapped.code, CODES.MODEL_FAILED)
  assert.equal(mapped.details.llmCode, 'MISSING_CREDENTIAL')
  assert.equal(mapped.details.status, 401)
  assert.equal(modelFailure(mapped, { stage: 'x' }), mapped, 'already diagnosable errors pass through')
})

/** Minimal Context stub: no llm service. */
function stubContext() {
  return { get: () => undefined }
}

/** One scripted `llm` service: `chunks(request, index)` returns stream chunks. */
function scriptedLlm(chunks) {
  const calls = []
  return {
    calls,
    stream(request) {
      const answer = chunks(request, calls.length)
      calls.push(request)
      return (async function* () {
        for (const chunk of answer) yield chunk
      })()
    },
  }
}

/** Context exposing only the scripted llm service. */
function llmContext(llm) {
  return { get: key => (key === 'llm' ? llm : undefined) }
}

const TEXT_ANSWER = [
  { type: 'text-delta', text: ' 结论文字 ' },
  { type: 'usage', usage: { inputTokens: 11, outputTokens: 7 } },
  { type: 'finish', reason: { kind: 'stop' } },
]

test('info: reports unavailable when the llm service is missing', async () => {
  const service = new PocketLlmService(stubContext(), normalizeConfig(undefined), { version: 'test' })
  const info = await service.info()
  assert.equal(info.available, false)
  assert.equal(info.reason, 'llm-service-missing')
  assert.equal(info.model, 'deepseek-v4.1-flash')
  assert.equal(info.provider, 'gw')
  assert.equal(info.maxOutputTokens, DEFAULTS.maxOutputTokens)
  assert.equal(info.version, 'test')
  assert.equal(info.stats.modelCalls, 0)
})

test('info: reports unavailable when the provider route is not registered', async () => {
  const llm = { stream() {}, listProviders: () => [{ id: 'another-route' }] }
  const service = new PocketLlmService(llmContext(llm), normalizeConfig(undefined), { version: 'test' })
  const info = await service.info()
  assert.equal(info.available, false)
  assert.equal(info.reason, 'provider-not-registered:gw')
})

test('complete: sends the wire request once and returns text plus usage', async () => {
  const llm = scriptedLlm(() => TEXT_ANSWER)
  const service = new PocketLlmService(llmContext(llm), normalizeConfig(undefined), { version: 'test' })
  const result = await service.complete('系统指令', [{ role: 'user', content: '正文' }], 2048)
  assert.equal(result.text, '结论文字')
  assert.equal(result.finish, 'stop')
  assert.deepEqual(result.usage, { inputTokens: 11, outputTokens: 7 })
  assert.equal(llm.calls.length, 1)
  const request = llm.calls[0]
  assert.equal(request.system, '系统指令')
  assert.deepEqual(request.messages, [{ role: 'user', content: [{ type: 'text', text: '正文' }] }])
  assert.equal(request.maxTokens, 2048)
  assert.equal(typeof request.sessionId, 'string')
  const info = await service.info()
  assert.equal(info.stats.modelCalls, 1)
  assert.equal(info.stats.promptTokens, 11)
  assert.equal(info.stats.completionTokens, 7)
})

test('complete: omitted system stays absent and the configured ceiling is used', async () => {
  const llm = scriptedLlm(() => TEXT_ANSWER)
  const service = new PocketLlmService(llmContext(llm), normalizeConfig(undefined), { version: 'test' })
  await service.complete(undefined, [{ role: 'user', content: [{ type: 'text', text: '正文' }] }])
  assert.equal('system' in llm.calls[0], false, 'no empty system instruction is sent')
  assert.equal(llm.calls[0].maxTokens, DEFAULTS.maxOutputTokens)
})

test('complete: request shape is validated before any model call', async () => {
  const llm = scriptedLlm(() => TEXT_ANSWER)
  const service = new PocketLlmService(llmContext(llm), normalizeConfig(undefined), { version: 'test' })
  const invalid = [
    [undefined, 'not-an-array', undefined],
    [undefined, [], undefined],
    [undefined, [{ role: 'system', content: 'x' }], undefined],
    [undefined, [{ role: 'user', content: '' }], undefined],
    [undefined, [{ role: 'user', content: [{ type: 'image', url: 'x' }] }], undefined],
    [undefined, [{ role: 'user', content: 'x' }], 3],
    [42, [{ role: 'user', content: 'x' }], undefined],
  ]
  for (const args of invalid) {
    await assert.rejects(service.complete(...args), error => error instanceof PocketLlmError
      && (error.code === CODES.INVALID_REQUEST || error.code === CODES.TOO_LONG))
  }
  assert.equal(llm.calls.length, 0, 'invalid requests never reach the model')
})

test('complete: the character ceiling rejects oversized requests', async () => {
  const llm = scriptedLlm(() => TEXT_ANSWER)
  const config = normalizeConfig({ maxChars: 200, maxTotalChars: 400 })
  const service = new PocketLlmService(llmContext(llm), config, { version: 'test' })
  await assert.rejects(service.complete('x'.repeat(201), [{ role: 'user', content: 'y' }]),
    error => error.code === CODES.TOO_LONG && error.details.field === 'system')
  await assert.rejects(service.complete('x'.repeat(200), [{ role: 'user', content: 'y'.repeat(201) }]),
    error => error.code === CODES.TOO_LONG)
  await assert.rejects(service.complete('x'.repeat(200), [
    { role: 'user', content: 'y'.repeat(150) },
    { role: 'user', content: 'z'.repeat(150) },
  ]), error => error.code === CODES.TOO_LONG && error.details.field === 'request')
})

test('complete: a provider error finish becomes model-failed', async () => {
  const llm = scriptedLlm(() => [
    { type: 'write' },
    { type: 'finish', reason: { kind: 'error', failure: { code: 'TRANSPORT', message: 'boom', status: 502 } } },
  ])
  const service = new PocketLlmService(llmContext(llm), normalizeConfig(undefined), { version: 'test' })
  await assert.rejects(service.complete(undefined, [{ role: 'user', content: 'x' }]),
    error => error.code === CODES.MODEL_FAILED && error.details.llmCode === 'TRANSPORT')
  const info = await service.info()
  assert.equal(info.stats.lastError.code, CODES.MODEL_FAILED)
})

test('complete: a reasoning block around the answer is skipped, not fatal', async () => {
  const answer = [
    { type: 'block-start', blockType: 'reasoning' },
    { type: 'reasoning-delta', text: '先想一想' },
    { type: 'block-end', block: { type: 'reasoning', text: '先想一想' } },
    { type: 'block-start', blockType: 'text' },
    ...TEXT_ANSWER,
    { type: 'block-end', block: { type: 'text', text: ' 结论文字 ' } },
  ]
  const service = new PocketLlmService(llmContext(scriptedLlm(() => answer)), normalizeConfig(undefined), { version: 'test' })
  const result = await service.complete(undefined, [{ role: 'user', content: 'x' }])
  assert.equal(result.text, '结论文字', 'reasoning never leaks into the answer')
  assert.equal(result.finish, 'stop')
})

test('complete: truncation, empty output and non-text blocks are distinct failures', async () => {
  const cases = [
    [[{ type: 'finish', reason: { kind: 'max-tokens' } }], CODES.TRUNCATED],
    [[{ type: 'finish', reason: { kind: 'stop' } }], CODES.EMPTY_OUTPUT],
    [[{ type: 'block-start', blockType: 'tool_use' }], CODES.NON_TEXT],
    [[{ type: 'tool-call-delta', name: 'x' }], CODES.NON_TEXT],
    [[{ type: 'text-delta', text: 'x' }], CODES.INCOMPLETE],
  ]
  for (const [chunks, code] of cases) {
    const service = new PocketLlmService(llmContext(scriptedLlm(() => chunks)), normalizeConfig(undefined), { version: 'test' })
    await assert.rejects(service.complete(undefined, [{ role: 'user', content: 'x' }]),
      error => error.code === code, `${code} expected`)
  }
})

test('complete: a stalled stream hits the request deadline', async () => {
  const llm = {
    stream(request) {
      return (async function* () {
        await new Promise((resolve, reject) => {
          request.signal.addEventListener('abort', () => reject(request.signal.reason), { once: true })
        })
        yield { type: 'finish', reason: { kind: 'stop' } }
      })()
    },
  }
  const config = normalizeConfig({ timeoutMs: 1000, chunkTimeoutMs: 1000 })
  const service = new PocketLlmService(llmContext(llm), config, { version: 'test' })
  await assert.rejects(service.complete(undefined, [{ role: 'user', content: 'x' }]),
    error => error.code === CODES.TIMEOUT)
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
  markRemoteMethods(Sample.prototype, [{ method: 'ping' }])
  assert.equal(remoteEndpointsOf(Sample.prototype).length, 2)
})

test('remote markers: the real service exports exactly info and complete', () => {
  assert.deepEqual(remoteEndpointsOf(PocketLlmService.prototype), [
    { method: 'info' }, { method: 'complete' },
  ])
})
