# Tasks

## 1. Option and per-session setting

- [x] 1.1 Add the option `claude-manager-scroll-speed` (3 by default) and include `env.CLAUDE_CODE_SCROLL_SPEED` in the `--settings` JSON. Verify with tests: default value, chosen value, `nil` and invalid values without an `env` key, remote session, resume with the current value, and the hooks unchanged. `nice -n 20 make` passes in full.
- [x] 1.2 Document the option in `README.md`: what it does, default value, that it is applied on create or resume, and that `nil` respects Claude Code's own configuration. Verify that the README's `setopt` example evaluates without error.

## 2. Check with real Claude Code

- [x] 2.1 Manual test: in a new local session and in a remote one, one notch of the wheel advances 3 lines; with the option set to `nil`, it advances 1 if the user has no other speed configured. Note the result in this task.
  Result (2026-12-22, Claude Code 2.1.355 locally): the user confirmed with their mouse that it works in a local session and in one on the Mac. Measured separately locally, with wheel events sent to the terminal and the JSON the code generates: 3 lines per event with the default value and 1 with `nil`. The `nil` case was not tested on the Mac.
