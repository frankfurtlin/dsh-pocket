# dsh-pocket-translate

Host-only DSH plugin that exposes one Typert Remote namespace, `pocketTranslate`, so the
DSH Pocket digest pipeline can turn one news item into a structured Chinese summary plus a
3-6 section full-text dig, with a single model request per item.

- model route: `opencode-go` / `qwen4-max` (the profile's `llm-pi-ai` provider)
- one-shot: no Session, no Agent history, no tools
- methods: `limits`, `summarize`, `stats` (the old `translate` method was removed in 1.2.0)
- bounded in-memory cache, per-call deadline, diagnosable codes

Full behaviour, configuration and failure codes: [docs/DETAIL.md](docs/DETAIL.md).
Verification: `node verify/summarize-live.mjs --journal`.

```sh
node --test test/unit.test.mjs   # offline unit tests (no model, no network)
npm run check                    # node --check on every module
```
