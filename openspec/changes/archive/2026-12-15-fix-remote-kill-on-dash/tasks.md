# Tasks

## 1. Portable script to end the orphan

- [x] 1.1 Add `dash` to `manifest.scm`. It is verified with `guix shell --pure -m manifest.scm -- dash -c 'echo ok'`.
- [x] 1.2 Extract `claude-manager-core--end-orphan-script (pgid)` and change the commands to `kill -TERM -PGID` and `kill -0 -PGID` (D1, D2). It is verified with new tests that run the script with `dash` and with `bash` against a real group:
  - the group ends and the script exits with 0;
  - a group that ignores TERM makes the script exit with 1;
  - a PGID that no longer exists exits with 0.

  The tests must fail with dash before the fix.
- [x] 1.3 Confirm that T100 and T101 of `test/claude-manager-remote-core-test.el` still pass with the local `/bin/sh`, and that the whole suite passes: `guix shell --pure -m manifest.scm -- make compile lint test`.

## 2. Integration

- [x] 2.1 Open the PR to `dev`. After the merge, integrate `dev` into `ci/add-github-ci` and confirm that `test (31.1)` of PR #19 ends in green, with T100 and T101 passing on the Ubuntu runner.

## Workflow follow-up

- Archive the change when the PR is merged.
