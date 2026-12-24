# Tasks

## 1. Sweep

- [x] 1.1 Make the probe of `claude-manager-channel.el` recognize a refusal in any language (decision 1). Verify with tests that, with translated system messages, an abandoned socket is deleted and a live one is kept, and that the existing sweep tests still pass.
- [x] 1.2 Run `nice -n 20 make compile`, `lint` and `test` inside `guix shell --pure -m manifest.scm` and verify that they pass.
