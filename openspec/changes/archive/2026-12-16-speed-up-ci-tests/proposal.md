# Proposal

## Why

The CI job went from ~370 s (15-12) to ~620 s (median of 8 green runs on 16-12, worst case 640 s), and the `Test` step is 93 % of that. In run 49707407242, 39 tests add up to 423 s of 595 (71 %) because they wait for the real production timeout (10, 14, 15, 17 s) against real processes or clocks; each new feature with a cap adds more than 10 s per shell. The setup (Emacs, apt, ELPA) is only ~40 s, so caching does not solve the problem.

## What Changes

- **Injectable scheduler**: `claude-manager-run-at-time-function` (by default `run-at-time`), with the wrappers `claude-manager-run-at` and `claude-manager-cancel-timer`, next to `claude-manager-clock-function`. A fake timer queue advances with the tests' fake clock. The one-shot timers with a deadline or delay (asynchronous ssh and remote title timeouts, password lifetime, deferred save and redisplay, eat resync, worktrees) go through the scheduler, and their tests run in milliseconds. It is the basis of the next change on asynchronous operations, which will rewrite as timers the polling loops with `sleep-for`; that is why this change does not touch them and only shortens their tests (next item).
- **Let-bindable timeouts**: the time `defconst`s (`core--kill-grace`, `--agents-timeout`, `--background-stop-wait`, `remote--preflight-timeout`, `--title-timeout`, `--connect-timeout`, …) become internal `defvar`s, and the generated scripts (`stop-background`, remote host cleaner, `end-orphan`) receive their times (`timeout 14/5/3`, the 10 s wait, the `sleep 5`s) from those variables instead of literal numbers. The integration tests run them with short values.
- **Real contract preserved**: an instant test verifies the relations between the caps (e.g. script cap < ssh cap; resume cap ≤ 17 s; spec bounds: 10 s preflight, 15 s remote cleanup, 60 s to MUERTA (dead)). A single `:slow` test is kept per contract with the real values.
- **Tests isolated to run in parallel**: the test files stop loading tests from other files (the shared helpers are separated into `*-helper.el` modules), and the fixed conversation identifiers that the code looks up in the process table (`claude-manager-test-bg-claude-id` and similar) become unique per process.
- **`make test` in parallel**: one Emacs process per file with `make -j`, with the joined log for `check-skips`. CI is still a single job.
- **Before/after measurement**: the baseline is the one above; the change is accepted with the median and worst case of 5 CI runs, without losing any test of the baseline (764, see baseline.md; the change adds new tests) and with the same 2 allowed skips.

Out of scope: caching apt or ELPA (measured saving ≤ 20 s), splitting into several jobs, and running `:slow` only towards `main` or in a cron.

## Capabilities

### New Capabilities

None.

### Modified Capabilities

None. The user-visible caps that the specs set (`remote-sessions`: 10 s, 15 s, 60 s) do not change value; the change only makes them injectable for the tests. The change declares `skip_specs: true`.

## Impact

- `claude-manager-core.el`, `claude-manager-remote.el`: injectable clock/wait, `defconst` → `defvar`, parameterized scripts.
- `test/`: helpers separated from the tests, unique IDs, deadline tests with a fake clock, tests of relations between caps, removal of redundant real waits.
- `Makefile`: parallel test target and joined log; `.github/workflows/ci.yml` and, if needed, `.github/scripts/check-skips`.
- No new dependencies, no real `claude` or API keys.
