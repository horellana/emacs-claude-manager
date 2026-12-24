# Tasks

## 1. Leaving PERMISSION

- [ ] 1.1 Keep the askers and the state behind PERMISSION in the session (decisions 2 to 4). Verify with tests every scenario of the spec about subagents, and that the current state tests pass unchanged.
- [ ] 1.2 Clear PERMISSION when the title goes from idle to working (decision 1). Verify with the measured sequences, and with titles in another order, without a mark or with an unknown one.

## 2. Verification

- [ ] 2.1 Update `docs/usage.md` and `docs/how-it-works.md`.
- [ ] 2.2 Run `make compile`, `lint` and `test` inside `guix shell --pure -m manifest.scm` and verify that they pass.
- [ ] 2.3 With a real Claude Code session launched from the package, approve a slow command and verify that the row leaves PERMISSION before it ends, and that typing without answering does not change it.
