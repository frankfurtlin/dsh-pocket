# Pocket translate

`pocketTranslate` is a Host-only DSH plugin with one capability: turn one news item into a
structured Chinese summary plus a 3-6 section full-text dig, with a single model request per
item. Version 1.2.0 removed the `translate` method — the phone app's reader no longer
translates, because the summary itself is already Chinese.

## What it exposes

Three unary Typert Remote methods under the namespace `pocketTranslate`, reachable over the
Host's shared `/api` channel or over the Gateway WebSocket:

| Endpoint | Arguments | Result |
|---|---|---|
| `pocketTranslate/limits` | none | `{available, model, provider, maxTextChars, maxTexts, maxTotalChars, timeoutMs, maxOutputTokens, defaultTargetLanguage, modelListed, summary: {promptVersion, maxTexts, cache}, stats, version}` |
| `pocketTranslate/summarize` | flat named arguments `texts`, optional `titles` (same length), optional `targetLanguage`, optional `articles` (`[{text?}]`, same length rule as `titles`) | one `{tldr, points, why, detail}` object per input, or `null` for an item that failed. `detail` is `{sections, chars, basis}`, or `null` when the answer carried no usable detail |
| `pocketTranslate/stats` | none | summary cache counters plus token totals, for operators |

An HTTP call is the ordinary Connection RPC envelope:

```http
POST /api/pocketTranslate/summarize
Content-Type: application/json

{"type":"client-request","rpcId":"<uuid>","method":"pocketTranslate/summarize",
 "payload":{"args":{"texts":["…"],"titles":["…"]}}}
```

Arguments are the service method's own parameter names — `texts`, `titles`,
`targetLanguage`, `articles` — so there is no nested `request` object and every field except
`texts` is optional. A success answers
`{"type":"server-response","rpcId":…,"result":{"ok":true,"value":[{"tldr":"…","points":["…"],"why":"…","detail":{…}}]}}`,
and a failure keeps its identity in `result.error`:

```json
{"ok":false,"error":{"code":"pocket-translate/timeout","message":"model request exceeded 45000 ms","details":{"stage":"deadline","timeoutMs":45000}}}
```

`summarize` never selects a model: the route is fixed by the row's config, so a caller
cannot spend tokens on a different model by accident.

## The model call

The plugin calls the Host `llm` service on the configured route — `opencode-go` with the
exact model id `qwen4-max` by default, i.e. the profile's `llm-pi-ai` provider. It uses only
the public service surface: `prepareCall()` resolves the route and validates the request,
then the prepared call streams exactly once.

Every item is an independent request:

- one fixed `system` instruction (the `summary-v2` prompt) and one user message carrying the
  title, the summary text and, when supplied, the fetched article body — no Agent history, no
  conversation, no tools, no Session record;
- `sessionId` carries a process-wide pseudo id only because the `opencode-go` route needs a
  stable session header; nothing is persisted under it;
- `maxTokens` is capped (`maxOutputTokens`, 4096 by default) and the resolved call config is
  passed through unchanged, because a prepared call rejects any drift.

## Summaries

`summarize` runs the fixed `summary-v2` prompt (Chinese, strict JSON, 3-5 points, keeps
numbers and proper nouns, no Markdown) and parses the answer itself. One call produces both
halves of one item:

- **Summary** — `{tldr, points, why}`, the list text the app renders.
- **Detail** — `{sections: [{h, p}], chars, basis}`. With an `articles[i].text` the prompt
  asks for `basis: "fullText"` and 3-6 sections covering different facets of the original
  text; without one it asks for `basis: "summary"` and exactly 3 sections built only from
  the supplied summary. `h` is at most 8 characters, `p` 120-300 characters, the whole dig
  700-1500 characters; the parser clips an over-long paragraph at a natural boundary, drops
  a paragraph under the floor, trims trailing sections while the total is over budget, and
  returns `null` detail rather than padding or inventing text. A missing detail is a parse
  failure on the first attempt (so the retry asks for it) but only drops `detail` on the
  final attempt — the summary is never lost because of it.
- **One retry.** A first answer that is not a usable summary (bad JSON, missing fields,
  fewer than three points, an over-long headline) is asked again once with a repair
  instruction. A second failure makes that item `null` — never a half-filled object.
- **Per-item isolation.** The result array always matches `texts`; one `null` never rejects
  the batch, so a publisher can keep the other items. Items are summarised one at a time
  because the upstream route returns transport errors when several long generations start
  together.
- **Length.** The prompt asks for a 60-character headline and 20-60 characters per point;
  the parser tolerates a complete sentence up to 66 characters, splits an over-long point
  into two complete clauses while the list has room, and only then clips at a sentence or
  clause boundary. A cut never lands mid-number or mid-word.

## Caching, concurrency and deadlines

- **Caching.** Successful summaries are cached in memory under
  `sha256(title + text + bodyHash + promptVersion)`; bumping `PROMPT_VERSION` in
  `lib/summary.js` invalidates every entry, and a changed article body invalidates just that
  item. The cache is LRU-bounded by entries (512) and characters (4,000,000) and expires
  after 6 hours. A hit performs no model request, so it also costs no tokens. Cache state is
  process-local and intentionally not persisted.
- **Concurrency and deadlines.** Model requests share a semaphore (3 concurrent). One whole
  call has a 60 s deadline and one model request 45 s; a deadline abort surfaces as
  `pocket-translate/timeout`, and a client disconnect surfaces as
  `pocket-translate/cancelled`. There is no automatic retry beyond the single summary parse
  retry, so a failure cannot bill twice behind the caller's back.

## Configuration

The Loader row accepts these fields; everything else is rejected at activation, and every
field has a documented default:

| Field | Default | Meaning |
|---|---|---|
| `provider` | `opencode-go` | `llm` provider route id |
| `model` | `qwen4-max` | exact model id on that route |
| `maxTextChars` | `4000` | per-entry ceiling in UTF-16 code units |
| `maxTexts` | `32` | maximum entries in one `texts` array |
| `maxTotalChars` | `40000` | maximum characters per call |
| `timeoutMs` | `60000` | deadline for one whole Remote call |
| `chunkTimeoutMs` | `45000` | deadline for one model request |
| `maxOutputTokens` | `4096` | requested output-token ceiling |
| `maxConcurrent` | `3` | concurrent model requests |
| `cacheMaxEntries` | `512` | cache entry ceiling |
| `cacheMaxChars` | `4000000` | cache character ceiling |
| `cacheTtlMs` | `21600000` | cache lifetime (6 h) |
| `defaultTargetLanguage` | `zh` | target used when the request omits one |

## Failure codes

| Code | Meaning |
|---|---|
| `pocket-translate/invalid-request` | request shape, unknown field, or language tag is wrong |
| `pocket-translate/too-long` | `texts` entries or total characters exceed a limit |
| `pocket-translate/llm-unavailable` | no `llm` service, or the configured provider route is not registered |
| `pocket-translate/timeout` | call or request deadline elapsed |
| `pocket-translate/cancelled` | the caller's carrier signal aborted |
| `pocket-translate/model-failed` | provider finished with an error; `details.llmCode`/`status` name it |
| `pocket-translate/truncated` | the model stopped at the output-token ceiling |
| `pocket-translate/empty-output` | the model produced no visible text |
| `pocket-translate/non-text-output` | the model produced a non-text block or attempted a tool call |
| `pocket-translate/incomplete-stream` | the stream ended without a terminal finish chunk |
| `pocket-translate/summary-parse` | the summary answer was not usable JSON, or missed `tldr`/`why`/3-5 points |

Every failure carries `details.stage` (`validate`, `lookup`, `prepare`, `stream`, `model`,
`deadline`, `admission`) so a report says where it broke. Source text is never copied into a
failure, and the token usage of a failed attempt is not reported as a summary.

## Limits

- One summary is one billed model request, doubled only when the first answer fails to parse.
  A cached summary is free.
- The cache lives in the Host process; a restart starts empty, and multiple Host processes do
  not share it.
- Summary quality depends on the routed model, not on this plugin. The full-text dig is only
  as good as the article body the caller supplies in `articles`; without one the answer is
  explicitly marked `basis: "summary"`.
