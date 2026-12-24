# Tasks

## 1. Baseline

- [x] 1.1 Save in `openspec/changes/speed-up-ci-tests/baseline.md` the measured numbers against which the change is compared:
  - CI: job with median 608 s and worst case 640 s, `Test` step with median 567 s and worst case 597 s (12 runs of 16-12, see baseline.md);
  - the 20 slowest tests of run 49707407242;
  - local: `make test` serially, 561 s, 764 tests, 2 skips (before `add-panel-faces` they were 532 s and 668 tests).

  It is verified with the file in the diff and with the IDs of the cited runs.

## 2. Injectable scheduler (D1)

- [x] 2.1 Add `claude-manager-run-at-time-function` (by default `#'run-at-time`) next to `claude-manager-clock-function` in `claude-manager-model.el`, with the wrappers `claude-manager-run-at` (SECS FN &rest ARGS → timer) and `claude-manager-cancel-timer`. Add to `test/claude-manager-test-helper.el` a fake timer queue that installs itself with `claude-manager-test-with-clock`: advancing the clock N s fires the expired timers in order, without real waits, and cancelling removes the timer from the queue. It is verified with tests of the helper:
  - a 10 s timer fires on advancing 10 s and not before (it does not fire on advancing 9.9 s);
  - the advance takes less than 0.1 s of real time;
  - several timers fire in order of expiry;
  - a cancelled timer does not fire;
  - outside the helper, the function is `run-at-time`.
- [x] 2.2 Pass the one-shot timers through `claude-manager-run-at` and `claude-manager-cancel-timer`:
  - remote.el: the timeout of `--run-async`, the lifetime of the password and the timeout of `--read-remote-transcript`;
  - core.el: the deferred save;
  - events.el: the deferred redisplay;
  - host-eat.el: the resync;
  - worktrees.el: the computation timers, and their cancellation.

  The title's idle timer and the panel's repeating tick are left out (D1). Convert to the fake clock the timeout tests of those timers: the asynchronous ssh that does not respond, the title with hung ssh (except the `:slow` contract test of 4.2) and the worktrees computation that does not block. It is verified with those tests green, each below 1 s, with the same results as today (callback only once, nil value, dead process), and with the whole suite green.

## 3. Let-bindable timeouts and parameterized scripts (D2, D3)

- [x] 3.1 Turn into internal `defvar`s the time `defconst`s of `claude-manager-core.el` and `claude-manager-remote.el`, without changing their values. It is verified with `make compile` without warnings and with the suite green.
- [x] 3.2 Parameterize the times of `core--stop-background-script` (`timeout 14/5/3` and the 10 s wait) from variables. It is verified with:
  - a test that compares byte for byte the script with default values against the current text;
  - the tests of `stop-background-script-test.el` with short caps, all below 3 s each.
- [x] 3.3 Parameterize the times of the remote host cleaner (core.el:258, the `sleep 5`s) and of the `end-orphan` script (the grace before the KILL). It is verified with:
  - a byte-for-byte test with the default values;
  - the tests of "ssh killed / k leaves nothing on the host" and of `end-orphan-script-test.el` with short caps, below 3 s each.
- [x] 3.4 Lower with `let` the caps of the type 2 tests:
  - preflight and verify-password with a silent host;
  - remote title with hung ssh;
  - the resume tests that give up;
  - hung `core--local-agents`.

  It is verified with those tests below 3 s each.

Accepted exceptions to the 3 s target of 3.2 and 3.4 (user's decision, 16-12). All these tests pass; the times are from `make -j4 test` locally:
- `…-outer-cap-ends-a-hung-agents-query-and-leaves-nothing`: 5.1 s, because it runs dash and bash in the same test (2 × 2.5 s).
- `…-inner-stop-timeout-lets-the-wait-continue`: 4.3 s.
- `…-resume-keeps-asking-the-host-until-the-kill-grace-is-over-and-then-refuses-the-orphan`: 4.4 s, set that way by the plan (3 s grace + 2).
- `…-remote-preflight-gives-up-on-a-hung-agents-query-without-failing`: 5.2 s. It comes from the literal `timeout 5` of the preflight script, which was left out of scope.

## 4. Real contract preserved (D4)

- [x] 4.1 Add a unit test, without processes, of the relations between the default caps: stop script < ssh cap, internal times within the total cap, resume ≤ 17 s, preflight ≤ 10 s and remote cleanup ≤ 15 s (spec `remote-sessions`). It is verified by seeing that the test fails if any default value breaks a relation (checked by hand once) and passes with the current values.
- [x] 4.2 Leave a single `:slow` test with real values per contract: stop script (one shell), remote cleanup, preflight, remote title and resume. Remove the other redundant real waits. It is verified with `grep` of `:slow` (5 tests at most) and with those tests green within their real cap.

## 5. Isolation to run in parallel (D5)

- [x] 5.1 Move the shared macros and functions of `core-test.el`, `remote-core-test.el` and `hook-script-test.el` to `test/*-helper.el` modules. No `*-test.el` file may `require` another `*-test.el`. It is verified with:
  - a test that goes through `test/*-test.el` and fails if it finds that `require`;
  - running each file separately, so that the sum of executed tests equals the total of the whole suite, without duplicates.
- [x] 5.2 Make unique per Emacs process the fixed conversation IDs and short IDs of the remote helpers (`claude-manager-test-bg-claude-id` and similar). It is verified by running twice in parallel the files `remote-core-test.el` and `remote-ssh-test.el`, 5 times in a row: `resume-handles-the-background-session-before-the-orphan` and `resume-accepted-stops-the-remote-background-session-before-launching` never fail.

## 6. `make test` in parallel (D6)

- [x] 6.1 Rewrite the `Makefile` so that there is:
  - one target per test file, with its log in `test/.logs/` (ignored in `.gitignore`);
  - `make test` that joins them into a single log and fails if any file fails;
  - `make test-serial` with the current single-process mode;
  - `make test-unit` and `make test-bench` as today.

  It is verified with `make -j4 test` green and the joined log with the same total as `make test-serial` and 2 skips, with `make test-serial` green, and with `make test` failing when a test is broken on purpose (without committing).
- [x] 6.2 Add to `check-skips`, or to the corresponding CI test, a check that fails if a test name appears twice in the joined log. It is verified with a case in `claude-manager-ci-skips-test.el`.
- [x] 6.3 Make the `Test` step of `.github/workflows/ci.yml` run `make -j<N> test` and pass the joined log to `check-skips`, keeping the rule of not running as root. Update the development section of the `README.md` (how to run in parallel and serially). It is verified with `actionlint` if available and with the review of the diff.

## 7. Integration and measurement

- [x] 7.1 Open the PR to `dev` and get 5 green CI runs (with `workflow_dispatch` to repeat). Record in `baseline.md` the median and worst case of the job and of the `Test` step, against the baseline, with the same number of tests and the same 2 allowed skips. Set `-j` according to those numbers (open question of the design). It is verified with the before/after table in `baseline.md` and in the PR description.

## Workflow follow-up

- Archive the change when the PR is merged into `dev` and into `main`.
