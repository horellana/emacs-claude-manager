# Tasks

## 1. Window from the event

- [ ] 1.1 Forward `context_window_size` from the hook script, local and remote (decision 1). Verify with the captured events.
- [ ] 1.2 Decode it and keep it in the session (decisions 2 and 3). Verify that invalid values do not stop the event and that subagents do not change it.
- [ ] 1.3 Compute the percentage with it, in local and remote sessions (decision 4). Verify from `stop.json` that 50,000 tokens give 5%.

## 2. Fallback

- [ ] 2.1 Change the defaults of the two options (decision 5). Verify each listed family and a current model.
- [ ] 2.2 Update `docs/usage.md` and `docs/upgrading.md`.

## 3. Verification

- [ ] 3.1 Run `make compile`, `lint` and `test` inside `guix shell --pure -m manifest.scm` and verify that they pass.
