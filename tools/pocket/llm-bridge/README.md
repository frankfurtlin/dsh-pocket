# dsh-pocket-llm

Host-only DSH plugin exposing one Typert Remote namespace, `pocketLlm`, so a local
script (cron job, CLI, sidecar) can make a one-shot model call through the DSH
host's already-configured provider route.

- model route: whatever the profile's `llm-pi-ai` row configures (`gw` /
  `deepseek-v4.1-flash` by default)
- one-shot: no Session, no Agent history, no tools, no DSH write
- methods: `info`, `complete`
- **thinking is not the answer**: a `reasoning` block is skipped (its tokens still
  count against `maxOutputTokens`), a tool call is still fatal
- **no prompt and no answer parsing**: the caller owns the prompt, the expected
  JSON shape and every validation rule, so content changes never require a DSH
  restart

Full behaviour, configuration and failure codes: [docs/DETAIL.md](docs/DETAIL.md).

```sh
node --test test/unit.test.mjs   # offline unit tests (no model, no network)
npm run check                    # node --check on every module
node verify/complete-live.mjs --journal   # live call against the running host
```
