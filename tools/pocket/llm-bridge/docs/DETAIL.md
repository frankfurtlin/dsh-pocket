# dsh-pocket-llm — behaviour

`pocketLlm` is a Host-only DSH plugin with one job: let a local process (cron job,
CLI, sidecar) make **one-shot model calls** through the DSH host's already-configured
provider route. It owns credentials, routing and the wire envelope; the caller owns
the prompt, the expected answer shape and every validation rule.

That split is deliberate: changing a prompt or a character budget must not require a
DSH restart, because Host plugin code is imported into the running DSH process once.

## Wire surface

Two unary Typert Remote methods under the namespace `pocketLlm`, reachable over the
Gateway's `/api`:

| method | arguments | result value |
|---|---|---|
| `info` | none | `{available, reason?, provider, model, maxOutputTokens, timeoutMs, chunkTimeoutMs, maxConcurrent, maxMessages, maxChars, maxTotalChars, version, uptimeMs, stats}` |
| `complete` | `system` (string, optional), `messages` (array), `maxOutputTokens` (integer, optional) | `{text, usage, finish}` |

A request envelope:

```json
POST /api/pocketLlm/complete
{"type":"client-request","rpcId":"<uuid>","method":"pocketLlm/complete",
 "payload":{"args":{
   "system":"你是一个资讯精读引擎…",
   "messages":[{"role":"user","content":[{"type":"text","text":"标题：…\n正文：…"}]}],
   "maxOutputTokens":4096}}}
```

A success envelope carries `result.ok: true` and `result.value = {text, usage, finish}`;
`usage` is the provider's usage record (or `null`) and `finish` is the terminal reason
(`stop` for a usable answer). A failure carries `result.ok: false` and a structural
`{code, message, details}` error.

## Request rules

- `messages` must be a non-empty array of `{role, content}`; `role` is `user` or
  `assistant` (a system instruction goes in the separate `system` field).
- `content` is either a string or a non-empty array of `{type: "text", text: string}`
  blocks. Images, tool calls and other block types are rejected.
- The whole request is bounded by `maxChars` per field and `maxTotalChars` in total;
  a message array longer than `maxMessages` is rejected.
- `maxOutputTokens` defaults to the row's value and must be an integer from 16 through
  128000.
- One call is bounded by `timeoutMs`; one model request is bounded by `chunkTimeoutMs`.
  Concurrent model requests share a semaphore of `maxConcurrent`.

## Configuration

The Loader row may set every field; defaults are returned by `info`:

| field | default |
|---|---|
| `provider` | `gw` |
| `model` | `deepseek-v4.1-flash` |
| `maxOutputTokens` | `4096` |

> Thinking models (`deepseek-v4.1-flash`) count reasoning tokens against the same
> ceiling. A 4096 default is enough for a short answer, not for a 700-1500 character
> JSON: the call finishes as `pocket-llm/truncated` after burning the budget on
> reasoning. Callers that want a long structured answer pass `maxOutputTokens`
> explicitly (the digest pipeline uses 12000).
| `timeoutMs` | `120000` |
| `chunkTimeoutMs` | `90000` |
| `maxConcurrent` | `3` |
| `maxMessages` | `16` |
| `maxChars` | `20000` |
| `maxTotalChars` | `60000` |

`chunkTimeoutMs` must not exceed `timeoutMs`, and `maxChars` must not exceed
`maxTotalChars`. Unknown fields are rejected at activation rather than silently
ignored.

## Failure codes

| code | meaning |
|---|---|
| `pocket-llm/invalid-request` | the request shape violated the rules above |
| `pocket-llm/too-long` | a field exceeded `maxChars` / `maxTotalChars` / `maxMessages` |
| `pocket-llm/llm-unavailable` | no `llm` service, or the configured provider is not registered |
| `pocket-llm/timeout` | the call or the model request hit its deadline |
| `pocket-llm/cancelled` | the caller aborted |
| `pocket-llm/model-failed` | the provider returned a terminal error finish (`details.llmCode`) |
| `pocket-llm/truncated` | the model stopped at the output-token ceiling |
| `pocket-llm/empty-output` | the model produced no visible text |
| `pocket-llm/non-text-output` | the model tried a tool call or a non-text block |
| `pocket-llm/incomplete-stream` | the stream ended without a terminal finish chunk |

## Authentication

`/api` requires a browser-style session. A local script has no session cookie, so it
exchanges the process launch token from the systemd journal for one:

```
journalctl -u deepseek-harness.service | grep 'dsh web: …?token='
→ GET /connect?token=… (302 + Set-Cookie)
→ POST /api/pocketLlm/complete with that cookie
```

The token and cookie stay in memory; logs print at most their lengths.

## What it deliberately does not do

No prompt, no JSON parsing, no answer cache, no retries, no Session, no tools, no
history. A caller that needs a structured answer asks for JSON itself and validates
it itself — `tools/pocket/digest.py` in this repository is the reference caller.
