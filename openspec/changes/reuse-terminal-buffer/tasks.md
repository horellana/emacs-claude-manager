# Tasks

## 1. Restart in the same buffer

- [x] 1.1 Add `claude-manager-host-last-buffer` and `claude-manager-host-restart` to the interface with their defaults (decision 2). Verify with backend contract tests that a backend without its own methods keeps working.
- [x] 1.2 Implement both in the eat backend: reuse, erase, letting go of the old handle and failed starts (decisions 3, 4 and 5). Verify with tests of repeated restarts, a killed, renamed or repurposed buffer, a start that signals, a late end of the old process, the old handle being killed, and `kill-buffer-hook` not growing.
- [x] 1.3 Correct old window positions on first display (decision 6). Verify in a real terminal Emacs with a visible buffer, two windows, and a hidden buffer shown with `switch-to-buffer` and with `previous-buffer`, and that a later scroll position is respected.

## 2. Sessions

- [x] 2.1 Restart in `core` when the session has a handle (decision 3). Verify with tests, local and remote, that resuming keeps one buffer and its name, and that the buffer is intact during CONFIRM and after a resume that fails, is declined or is cancelled.
- [x] 2.2 Kill the dead buffer when forgetting (decision 7). Verify with tests with and without a buffer, and with a session loaded from the registry.
- [x] 2.3 Show the dead buffer when opening a DEAD row (decision 8). Verify with tests with and without a buffer, and that going to the next waiting session does not change.
- [x] 2.4 Update the documentation that describes opening, resuming and forgetting a session, if any. Verify that it matches the specs.

## 3. Closing

- [x] 3.1 Run `nice -n 20 make compile`, `lint` and `make -j4 test` inside `guix shell --pure -m manifest.scm` and verify that they pass.
- [ ] 3.2 Resume a real session twice in a graphical Emacs, one of them after dropping a real SSH connection, and verify that there is one buffer, in the same window and without a repeated conversation.
