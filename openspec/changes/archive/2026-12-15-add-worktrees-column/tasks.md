# Tasks

## 1. Asynchronous execution core (D3)

- [x] 1.1 Implement `claude-manager-remote--run-async`:
  - with REMOTE it runs the command over ssh; with REMOTE nil, through `sh -c`;
  - it calls the callback only once with `(EXIT STDOUT STDERR)`;
  - it has a timeout, and in that case `EXIT` is nil and the process is killed.

  Verify with integration tests that use the ssh stub and real `sh`:
  - output and exit code;
  - stdin;
  - timeout, with no live process afterwards;
  - the callback is called only once;
  - Emacs keeps responding during a 5 s command.
- [x] 1.2 Reimplement `claude-manager-remote--run` as a synchronous wrapper around `--run-async`, with the same contract and the same timeout. Verify that the existing preflight, `end-orphan` and password verification tests pass without modifying them.

## 2. Measurement script and parser (D2)

- [x] 2.1 Write the POSIX `sh` measurement script: `COMMON`, `WT`, `INSIDE` outputs and error codes 3, 4 and 5. Verify with integration tests on real temporary repos:
  - without worktrees;
  - two worktrees in `.claude/worktrees/`;
  - a worktree in `../otro`, which does not count;
  - a prunable worktree, which does not count;
  - a session inside a worktree (`INSIDE`);
  - hardlinks between worktrees, which count only once;
  - a directory outside git;
  - a path with spaces.

  Run each case under `dash` and `bash`.
- [x] 2.2 Implement the parser of the script output into `(:common :count :kb :inside-paths)`. Verify with unit tests:
  - unknown lines ignored;
  - empty output;
  - truncated output;
  - exit code other than 0, which counts as failure.
- [x] 2.3 Test the script remotely with the ssh stub, wrapped with `claude-manager-remote--login-command`. Verify that the result matches the local case and that no TRAMP connection is opened.

## 3. Cache, trigger and interval (D4, D5)

- [x] 3.1 Implement the cache by repo key `(host . git-common-dir)`, with the `(host . dir)` → repo mapping. Verify with unit tests:
  - two sessions of the same repo converge to the same state;
  - the same path on different hosts gives different keys;
  - the `*` mark is assigned only to the session inside a worktree.
- [x] 3.2 Implement the scheduler with the injectable clock `claude-manager-clock-function` and the injectable computation runner. Verify with unit tests:
  - minimum interval of 60 s, which after consecutive events ends in a single recomputation;
  - never two simultaneous computations;
  - an event during a computation marks the repo as dirty and relaunches it when it ends;
  - the forced refresh skips the interval;
  - MUERTA sessions do not trigger computations;
  - without events there are no computations.
- [x] 3.3 Connect `Stop`, `SubagentStop` and `SessionEnd` in `claude-manager-events.el` so that they mark the repo and defer the scheduler. Verify:
  - with a test, that the handler returns without launching processes;
  - that the event handler latency test stays below 50 ms.
- [x] 3.4 Implement the failure and the 30 s timeout: the last value is kept with `?` and there is no retry until the next event. Verify with tests:
  - a simulated slow `du` (`sleep`) is cancelled at 30 s, with the timeout rebound to a short value in the test;
  - a `git` missing from PATH gives `?`;
  - a successful computation after a failure removes the `?` mark.

## 4. Panel and commands (D6)

- [x] 4.1 Implement the pure formatting of the `WT` cell. Verify with a table of cases:
  - `2 1.2G`, `3 340M`, `1 12K`;
  - with `*`, with `?`, with `*` and `?`;
  - `…`;
  - empty cell when `n = 0`, the session is MUERTA or it was never computed;
  - limits of 10 and of 1024 in each unit.
- [x] 4.2 Add the `WT` column (width 8, between Ctx and Host) to the panel format and entries. Verify with panel tests that the header includes `WT` and that the row shows the cached value.
- [x] 4.3 Make `claude-manager-refresh` (`g`) force the recomputation of the repos of the live sessions without repeating any. Verify with a test that two sessions of the same repo cause a single computation.
- [x] 4.4 Document the `WT` column in `README.md`:
  - what it counts (only `.claude/worktrees/`);
  - that the value is per repo;
  - the `*` and `?` marks;
  - when it is recomputed.

  Update the panel screenshots if there are any. Verify that the text matches the behavior of the tests.

## 5. Full verification

- [x] 5.1 Run `make compile && make lint && make test` under `guix shell --pure -m manifest.scm`. Verify that there are no failures and that no skips appear outside `.github/ci-allowed-skips` (with `check-skips`).
- [x] 5.2 Manual test in the user's Emacs:
  - a local session with `claude --worktree` shows `1 <size>*`;
  - another session of the same repo shows the same value without `*`;
  - a remote session on `mac` shows its value;
  - `g` recomputes.

  Note the result in the PR.

  Result (2026-12-24, isolated Emacs, real sessions): the first pass failed on `mac`, which showed `?`, because macOS `/bin/sh` (bash 3.2) does not accept `case` patterns without `(` inside `$(...)`. With the fix all four points pass: `1 2.9M*` and `1 2.9M`, both locally and on `mac`, and `1 4.8M` after adding 2 MB and pressing `g`. The worktree was created with `claude --worktree` and the session was opened inside it from the panel.

## Workflow follow-up

- Create the separate change to migrate the preflight, `end-orphan` and the password verification to `--run-async`.
- Archive the change after the merge into dev.
