# Tasks

## 1. Stub log without races

- [x] 1.1 Write a stress test that launches at once many invocations of the stub, with arguments of more than 8 KiB, while another part reads `claude-manager-remote-test-calls` in a loop. It must check:
  - no read signals an error;
  - at the end there are exactly N calls, with the exact argv of each one.

  Verified by showing that it fails locally before the fix, in 3 of 3 runs.
- [x] 1.2 Change `test/bin/ssh-stub` and `claude-manager-remote-test-calls` to one record per file with atomic renaming (D1, D2). Verified with the test of 1.1 green and with the existing tests of the stub and the helpers without changes of behavior.
- [x] 1.3 Adapt the other uses of the log (D3): the creation of the directory in the helper, the recognition of preflight processes and the password search in `claude-manager-ssh-stub-test.el`. Verified with those tests green and by checking that the password search goes over real files, for example with a test that plants the password in a record and sees that the check fails.
- [x] 1.4 Full suite: `guix shell --pure -m manifest.scm -- make compile lint test`, with the output passed through `check-skips`. Verified with 0 failures and only the allowed skips.

## 2. Integration

- [x] 2.1 PR to `dev` with `test (31.1)` green; then, PR from `dev` to `main`.

## Workflow follow-up

- Archive the change when it is in `main`.
