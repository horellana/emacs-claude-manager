# Design

## Context

See proposal.md (Why) for the measurement. Relevant current state:

- The package already has an injectable clock: `claude-manager-clock-function` (by default `#'float-time`) read by `claude-manager-now` in `claude-manager-model.el`, and the test helper `claude-manager-test-with-clock` / `claude-manager-test-set-clock` / `claude-manager-test-run-timers`. The model and the panel use it, but not `core` or `remote`.
- There are two kinds of wait with a deadline in `core` and `remote`:
  1. **Polling a query** (`core--stop-local-background`, core.el:427; `core--await-remote-end`, core.el:519): the loop queries, looks at `float-time` and sleeps with `sleep-for`. The "process" it observes is a query that the test already controls with stubs.
  2. **Waiting on a live process** (`core--local-agents`, core.el:392; `remote--run`, remote.el:137): `accept-process-output` against a real process until a deadline, and then it kills it.
- The generated shell scripts (`core--stop-background-script`, the remote host cleaner of core.el:258, `end-orphan`) carry the times as literal numbers and run under real `dash` and `bash` with the coreutils `timeout`.
- The timeouts are `defconst`. Several tests already lower them with `let` (core-test.el:1372 sets `background-stop-wait` to 1), so dynamically they already behave as special variables.
- Several test files `require` other test files (`remote-ssh` → `remote-core` → `core-test`), so, when running a file, ERT also runs the loaded tests. In a local trial with 4 processes 1264 tests ran instead of 668, and 2 resume tests that pass serially failed. The hypothesis is that the search for orphans by conversation ID sees processes with the same fixed ID from another test process.

## Goals / Non-Goals

**Goals:**
- That no test waits in real time for a production cap, except one `:slow` test per contract.
- That the suite can be run in parallel processes without duplicating tests or interfering between processes.
- Not to change any user-visible cap or the observable behavior of the scripts on the remote host.

**Non-Goals:**
- A virtual clock for external processes: `timeout`, shell `sleep` and signals use the kernel clock and cannot be simulated from Emacs.
- Rewriting the polling loops (`core--stop-local-background`, `core--await-remote-end`): the next change on asynchronous operations turns them into timer chains on the scheduler of D1. Here they keep `float-time` and `sleep-for`, and their tests use short values via `let` (D2).
- Moving to the scheduler the idle timers (`run-with-idle-timer` of the title) and the repeating ones (the panel tick, `run-with-timer 1 1`): they stay with real timers.
- Changing the CI runner, the matrix or the number of jobs.

## Decisions

**D1. Injectable scheduler for one-shot timers.** Next to `claude-manager-clock-function`, `claude-manager-model.el` defines `claude-manager-run-at-time-function` (by default `#'run-at-time`) and two internal wrappers: `claude-manager-run-at` (SECS FN &rest ARGS), which returns a timer, and `claude-manager-cancel-timer`. The test helper keeps a fake timer queue that advances with `claude-manager-test-with-clock`. Moving the clock N s fires the expired timers in order, without real waits, and none fires ahead of time. The timers with a deadline or delay that today use one-shot `run-at-time` or `run-with-timer` move to the wrapper:
- the timeout of `--run-async` (remote.el);
- the lifetime of the remembered password (remote.el);
- the timeout of `--read-remote-transcript` (remote.el);
- the deferred save (core.el);
- the deferred redisplay (events.el);
- the eat resync (host-eat.el);
- the worktrees timers.

That way their timeout tests run with the fake clock.

This is the basis of the asynchronous operations of the next change. It is chosen instead of an injectable `sleep-function` because Emacs timers use real time and do not advance with the fake clock.
- Rejected alternative: `claude-manager-sleep-function`, an injectable wait in the polling loops. It only serves the loops with `sleep-for`, which the next change replaces with timers, so that work would be deleted later. Besides, it does not help the timers.
- Rejected alternative: `cl-letf` over `run-at-time` or `float-time` in each test. It is fragile (it affects ERT and everything else) and hides the dependency.
- The loops that wait on a live process (`core--local-agents`, `remote--run`) keep measuring against the real clock; they are shortened with D2.
- `claude-manager-timer-pending-p` (TIMER) is added to the API next to the wrappers. It says whether a real or fake timer is still scheduled, without having fired or been cancelled. It replaces the three `(memq tm timer-list)` checks (deferred save, redisplay, worktrees), because a fake timer is never in `timer-list`.
- Test helpers: `claude-manager-test-advance-clock` (SECS) moves the clock and fires the expired fake timers in order. `claude-manager-test-set-clock` fires nothing. `claude-manager-test-run-timers`, `-wait-until` and `-settle` fire one round of already expired fake timers without moving the clock, to keep the implicit firing of the save and the redisplay. `claude-manager-test-with-real-timers` goes back to the real `run-at-time` inside the fake clock.
- `claude-manager-remote-core-test-with` runs on real timers. It is an exception to the automatic fake queue, because the synchronous `claude-manager-remote--run` would wait forever for a fake timeout. As long as the next change does not make it asynchronous, a hung host would make the suite hang instead of failing the test.

**D2. Timeouts `defconst` → internal `defvar`, and integration tests with short values.** The change makes explicit that they can be lowered with `let` and avoids the compiler warning for binding a constant. The type 2, script and remote host tests run with caps of 1 to 2 s. The production value does not change.
- Rejected alternative: `defcustom`. The caps are part of the contract with the specs and with the ssh cap, not a user preference. Exposing them would invite breaking the relations of D4.

**D3. The generated scripts receive the times as arguments.** `core--stop-background-script`, the remote cleaner and `end-orphan` interpolate their times (`timeout 14/5/3`, the 10 s wait, the `sleep 5`s, the grace before the KILL) from the variables of D2, quoted as integers. The text of the script with the default values stays equal to the current one, byte for byte, and a test checks it, so the behavior on the remote host does not change.

**D4. The relations between caps are tested in an instant test, and the real value in a single `:slow` test per contract.** A unit test without processes verifies:
- the total cap of the stop script is less than the ssh cap;
- the internal times (`5 + n×3`) fit in the total cap;
- the resume gives up in 17 s or less;
- the preflight gives up in 10 s or less and the remote cleanup in 15 s or less, as set by the `remote-sessions` specs.

For each contract with a visible time there is a single test that measures it with the real value, marked `:slow`: stop script, remote cleanup, preflight, remote title and resume. The dash/bash variants of those tests run with short caps, except one.

**D5. Separate test helpers and unique IDs per process.** The shared macros and functions of `core-test.el`, `remote-core-test.el` and `hook-script-test.el` move to `test/*-helper.el`, and no test file does `require` of another test file again. A test checks that rule. The conversation IDs and short IDs that the code looks up in the process table are generated per process (with the pid and a counter) instead of being constants.

**D6. `make test` runs one Emacs per file with `make -j`.** Each file is a target that writes its log in `test/.logs/` (ignored by git); `make test` joins them into one log and fails if any fails. The parallelism is decided by `-j` (in CI, `-j$(nproc)`). `make test-unit` and `make test-bench` are kept, and `make test-serial` preserves the current single-process mode for debugging. `check-skips` reads the joined log. D5 guarantees that there are no repeated tests, and a test of the CI suite checks that no repeated names appear in the log.
- Rejected alternative: several CI jobs. Each job pays again some 40 s of setup and adds YAML, and the runner already has 4 vCPU, almost all idle while the tests wait.

**D7. Decisions taken when planning the tests (16-12).**
- (Replaced by D1 on 16-12.) The fake wait no longer exists. The fake timer queue installs itself inside `claude-manager-test-with-clock`, next to the fake clock. `killed-at` keeps being recorded with `float-time` as long as `core--await-remote-end` compares against `float-time`; the next change moves it to the injected clock when rewriting that loop.
- `:slow` is reserved for the 5 contract tests with real values (resume, stop script, remote cleanup, preflight, remote title). It is removed from the other tests that carry it today. All of them are also `:integration`, so `make test` and `make test-unit` choose the same tests as before.
- The test of relations of the stop script checks both relations: `stop + agents < cap` (at least one query after a hung stop) and `stop + 3×agents ≤ cap`.
- If a test file fails, `make test` still runs the others, leaves the joined log complete and ends with an error.
- The 15 s cap of the ssh call, today a literal in two `let`s, becomes a variable (`claude-manager-core--remote-call-cap`) so that D4 can compare it.

## Risks / Trade-offs

- [With short caps, a slow runner makes tests fail that pass today] → Use short but not minimal caps (1 to 2 s, never less than 10 times the polling interval). Measure 5 runs and check for intermittent failures before accepting.
- [A cap is unintentionally shortened in production] → The test of D3 compares byte for byte the script with the default values, and that of D4 compares the default values with the specs.
- [Running in parallel brings to light more races like that of the fixed IDs] → It is useful information, not noise. Each new failure is resolved with isolation (D5), not by going back to serial. `make test-serial` remains for comparing.
- [Parallel processes compete for CPU and lengthen the tests with real processes] → Accepted: the work is almost all waiting. The median and worst case will be measured.
- [The estimates (~2 min) are not met] → Acceptance is based on measured numbers, not on the estimate. If A alone already lowers enough, B can be left optional.

## Migration Plan

It only affects tests, Makefile and CI. It is reverted with `git revert` of the merge. `make test-serial` remains available as an alternative without parallelism.

## Open Questions

- (Resolved in 7.1.) In CI `-j4` is used, equal to the vCPU of the runner; see baseline.md.
