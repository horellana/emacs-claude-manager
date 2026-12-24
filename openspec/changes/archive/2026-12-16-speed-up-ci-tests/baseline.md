# Baseline

Numbers measured before the change. Acceptance (task 7.1) compares them with 5 CI runs after the change, with the same number of tests and the same 2 allowed skips.

## CI (GitHub Actions, `ubuntu-latest`, job `test (31.1)`)

Last 12 green runs with the whole suite, between 16-12 01:54 and 13:06 UTC:

| Run | Branch | Job (s) | `Test` step (s) |
|---|---|---|---|
| 49803688778 | dev | 598 | 562 |
| 49800162888 | ci/skip-tests-on-spec-only | 588 | 542 |
| 49799938523 | feat/add-panel-faces | 609 | 569 |
| 49720432986 | feat/add-panel-faces | 587 | 552 |
| 49719580455 | chore/propose-speed-up-ci-tests | 599 | 539 |
| 49707407242 | dev | 640 | 597 |
| 49705827919 | chore/archive-fix-ssh-stub-log-race | 637 | 579 |
| 49705376336 | dev | 602 | 565 |
| 49703813802 | chore/archive-add-worktrees-column | 637 | 584 |
| 49703026364 | dev | 636 | 586 |
| 49701146967 | feat/add-worktrees-column | 607 | 564 |
| 49696878956 | dev | 609 | 569 |

- **Job:** median 608 s, worst case 640 s.
- **`Test` step:** median 567 s, worst case 597 s.
- The setup (setup-emacs, apt, ELPA) adds ~40 s.

The reference run is 49803688778 (`dev` at `994d71c`): `Ran 764 tests, 762 results as expected, 0 unexpected, 2 skipped`, 561.8 s according to ERT. 39 tests over 3 s add up to 417 s (74 %).

Note: the proposal and the tasks cite 668 tests, which was the total when they were written. Afterwards `add-panel-faces` and `skip-tests-on-spec-only` were merged, so the number compared against now is 764.

## The 20 slowest tests (run 49803688778)

| s | Test |
|---|---|
| 29.0 | claude-manager-stop-background-script-gives-up-in-time-and-leaves-nothing-when-claude-stop-hangs |
| 29.0 | claude-manager-stop-background-script-gives-up-in-time-and-leaves-nothing-when-claude-agents-hangs |
| 20.9 | claude-manager-stop-background-script-fails-after-ten-seconds-when-the-session-ignores-the-stop |
| 20.9 | claude-manager-stop-background-script-counts-an-unreadable-agents-list-as-still-running |
| 20.7 | claude-manager-stop-background-script-counts-a-failing-agents-query-as-still-running |
| 16.3 | claude-manager-remote-read-transcript-title-kills-an-unresponsive-ssh-and-calls-back-once-with-nil |
| 15.1 | claude-manager-core-stopping-a-local-background-session-is-capped-when-stop-hangs |
| 14.7 | claude-manager-resume-gives-up-within-seventeen-seconds-when-the-remote-stop-hangs |
| 11.4 | claude-manager-resume-with-stop-running-t-still-fails-when-the-remote-background-session-does-not-stop |
| 11.3 | claude-manager-resume-gives-up-when-the-remote-background-session-does-not-stop |
| 11.0 | claude-manager-a-local-ssh-killed-leaves-nothing-on-the-host-even-if-the-login-shell-does-not-exec |
| 10.9 | claude-manager-a-local-ssh-killed-by-any-signal-leaves-no-remote-process-or-socket |
| 10.8 | claude-manager-remote-preflight-gives-up-on-a-silent-host-within-ten-seconds |
| 10.8 | claude-manager-resume-gives-up-when-the-remote-process-ignores-term |
| 10.8 | claude-manager-resume-with-stop-running-t-still-fails-when-the-remote-orphan-ignores-term |
| 10.7 | claude-manager-killing-a-remote-session-with-k-leaves-no-process-or-socket-on-the-host |
| 10.7 | claude-manager-killing-with-k-leaves-nothing-on-the-host-even-if-the-login-shell-does-not-exec |
| 10.3 | claude-manager-remote-verify-password-gives-up-on-a-silent-host-within-ten-seconds |
| 10.2 | claude-manager-host-eat-nw-showing-and-splitting-a-finished-session-raises-no-error |
| 10.1 | claude-manager-end-orphan-script-fails-after-ten-seconds-when-term-is-ignored-under-dash |

## Local

One run of `guix shell --pure -m manifest.scm -- make test` serially (16 cores), on 16-12:
- before `add-panel-faces`: 532 s, 668 tests, 2 skips;
- with `dev` + `ci-changes`: 561 s, 764 tests, 2 skips.

Exploratory trial with 4 processes, one per file: 299 s, but it ran 1264 tests (duplicated because of the `require`s between test files) and failed in 2 resume tests that pass serially. It is the motivation for D5; it is no use as a measurement.

## After

5 green CI runs of `perf/speed-up-ci-tests` (PR #43, branch with `dev` merged in `7693445`), on 16-12, with `make -j4 test`:

| Run | Event | Job (s) | `Test` step (s) |
|---|---|---|---|
| 49839538113 | pull_request | 155 | 102 |
| 49840256725 | workflow_dispatch | 151 | 111 |
| 49841038077 | workflow_dispatch | 167 | 127 |
| 49841818134 | workflow_dispatch | 171 | 123 |
| 49842595566 | workflow_dispatch | 178 | 119 |

In each one: 868 tests, 0 failures and the 2 allowed skips (`check-skips` green), with no repeated names.

| | Before: median / worst case | After: median / worst case | Change (median) |
|---|---|---|---|
| Job | 608 s / 640 s | 167 s / 178 s | −73 % |
| `Test` step | 567 s / 597 s | 119 s / 127 s | −79 % |

All the tests of the baseline (764) are run plus the new ones of the change and of `add-panel-faces`. The open question of the design about `-j` is resolved with `-j4`: the runner has 4 vCPU.
