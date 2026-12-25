# Tasks

## 1. Asynchronous check

- [x] 1.1 Make `claude-manager-hooks-programs` start no process and split the cache from the check (decisions 1, 2, 6 and 8). Verify with tests of the cache rules and of the instant refusal of a known unusable `nc`.
- [x] 1.2 Check `nc` as a step of creating and resuming a local session (decisions 3, 4, 5 and 7). Verify with tests of success, refusal, time limit and cancellation for both, that Emacs is not blocked by an `nc` that hangs, and that no background session is stopped when `nc` is unusable.
- [x] 1.3 Empty the list of allowed waits of the no-blocking test. Verify that the test passes without exceptions.

## 2. Closing

- [x] 2.1 Update the documentation that describes the check.
- [x] 2.2 Run `nice -n 20 make compile`, `lint` and `test` inside `guix shell --pure -m manifest.scm` and verify that they pass.
