# Baseline: how much the session commands block today

Measured on 2026-12-16 on `dev` (a157d9f), before any change of this change.

## Method

- **What is measured:** the time the call to `claude-manager-create` or `claude-manager-resume` takes to return. It is the time during which Emacs does not read the keyboard. A real timer does not work to measure it, because Emacs runs timers inside `accept-process-output` and `sleep-for` (verified on Emacs 31.1).
- **Load:**
  - The ssh stub (`test/bin/ssh-stub`) and the local `claude agents`/`claude stop` stub are wrapped in a script that sleeps `CM_BENCH_DELAY` seconds (0, 2 or 5) before each call.
  - The launch of Claude Code is replaced by an empty operation, because it is already asynchronous.
  - The questions are answered yes instantly; the keychain password is the correct one.
- **Repetitions:** 5 per case and delay. The median and the worst case are given, in seconds.
- **Environment:** Linux 7.3.6 x86_64, AMD Ryzen 7 PRO 4750U (16 threads), GNU Emacs 31.1, `guix shell -m manifest.scm`.
- **How to repeat it:**

  ```sh
  guix shell -m manifest.scm -- emacs -Q --batch -L . -L test -l ert \
    -l test/claude-manager-blocking-bench-test.el \
    --eval "(ert-run-tests-batch-and-exit '(tag :bench))"
  ```

## Results (before)

| Operation | Delay | Median (s) | Worst (s) |
|---|---|---|---|
| create remote | 0 | 0.24 | 0.28 |
| create remote | 2 | 2.26 | 2.29 |
| create remote | 5 | 5.22 | 5.27 |
| create remote, keychain locked | 0 | 0.42 | 0.45 |
| create remote, keychain locked | 2 | 4.49 | 4.54 |
| create remote, keychain locked | 5 | 10.48 | 10.53 |
| resume remote, nothing alive | 0 | 0.24 | 0.25 |
| resume remote, nothing alive | 2 | 2.26 | 2.31 |
| resume remote, nothing alive | 5 | 5.23 | 5.26 |
| resume remote, background | 0 | 0.45 | 0.48 |
| resume remote, background | 2 | 4.50 | 4.53 |
| resume remote, background | 5 | 10.43 | 10.51 |
| resume remote, orphan | 0 | 0.61 | 0.66 |
| resume remote, orphan | 2 | 4.65 | 4.68 |
| resume remote, orphan | 5 | 10.57 | 10.60 |
| resume remote, in the grace period | 0 | 13.35 | 13.51 |
| resume remote, in the grace period | 2 | 14.53 | 14.72 |
| resume remote, in the grace period | 5 | 23.07 | 23.10 |
| resume local, nothing alive | 0 | 0.02 | 0.03 |
| resume local, nothing alive | 2 | 2.03 | 2.03 |
| resume local, nothing alive | 5 | 5.03 | 5.03 |
| resume local, background | 0 | 0.06 | 0.08 |
| resume local, background | 2 | 6.09 | 6.10 |
| resume local, background | 5 | 5.02 | 5.03 |
| read local transcript 2 MiB | 0 | 0.00 | 0.02 |

## Reading

- **Each call to the host blocks Emacs for its whole time.** With 5 s of latency, creating or resuming blocks 5 s, and 10 s when there is a background session, an orphan or the keychain (two calls).
- **Resuming in the grace period of the kill is the worst case:** 13-23 s, because it repeats the preflight every second during the 12 s of grace.
- **"Resume local, background" with 5 s does not detect the background session.** `claude agents` exhausts its 5 s cap and the query counts as "there is no background session". The 2 s case reflects the real path: query, `claude stop` and another query, about 6 s.
- **The 2 MiB local transcript takes less than 20 ms:** it stays below the 50 ms threshold, so it is not touched (design non-goal).
- **The possible worst cases are larger than what was measured.** A host that does not respond, which exhausts the caps (10 s the preflight, 15 s each stop), was not measured.

## Results (after)

Measured on 2026-12-18 on `feat/non-blocking-session-ops` (9a0cc84), with the same method and the same environment, except that the benchmark runs with `nice -n 20` and no longer answers inline: it passes a CALLBACK and, when the operation pauses in CONFIRMAR, it also times the press of `R` (rows ", R"). Command: the one in the header of `test/claude-manager-blocking-bench-test.el`.

"Return" is what blocks Emacs (median and worst, in seconds). "Until the callback" is the median of the time until the operation ends; Emacs responds during all that time and it is not compared with the criterion.

| Operation | Delay | Return, median (s) | Return, worst (s) | Until the callback, median (s) |
|---|---|---|---|---|
| create remote | 0 | 0.002 | 0.007 | 0.21 |
| create remote | 2 | 0.002 | 0.005 | 2.20 |
| create remote | 5 | 0.002 | 0.005 | 5.21 |
| create remote, keychain locked | 0 | 0.001 | 0.002 | 0.35 |
| create remote, keychain locked, R | 0 | 0.001 | 0.001 | - |
| create remote, keychain locked | 2 | 0.002 | 0.002 | 4.45 |
| create remote, keychain locked, R | 2 | 0.001 | 0.001 | - |
| create remote, keychain locked | 5 | 0.002 | 0.002 | 10.47 |
| create remote, keychain locked, R | 5 | 0.001 | 0.001 | - |
| resume remote, nothing alive | 0 | 0.001 | 0.003 | 0.19 |
| resume remote, nothing alive | 2 | 0.001 | 0.001 | 2.21 |
| resume remote, nothing alive | 5 | 0.002 | 0.003 | 5.22 |
| resume remote, background | 0 | 0.001 | 0.002 | 0.39 |
| resume remote, background, R | 0 | 0.001 | 0.001 | - |
| resume remote, background | 2 | 0.001 | 0.002 | 4.46 |
| resume remote, background, R | 2 | 0.001 | 0.002 | - |
| resume remote, background | 5 | 0.002 | 0.002 | 10.46 |
| resume remote, background, R | 5 | 0.001 | 0.001 | - |
| resume remote, orphan | 0 | 0.001 | 0.002 | 0.56 |
| resume remote, orphan, R | 0 | 0.001 | 0.001 | - |
| resume remote, orphan | 2 | 0.001 | 0.002 | 4.58 |
| resume remote, orphan, R | 2 | 0.001 | 0.001 | - |
| resume remote, orphan | 5 | 0.001 | 0.002 | 10.58 |
| resume remote, orphan, R | 5 | 0.001 | 0.001 | - |
| resume remote, in the grace period | 0 | 0.002 | 0.004 | 12.82 |
| resume remote, in the grace period, R | 0 | 0.001 | 0.006 | - |
| resume remote, in the grace period | 2 | 0.002 | 0.006 | 17.54 |
| resume remote, in the grace period, R | 2 | 0.001 | 0.001 | - |
| resume remote, in the grace period | 5 | 0.001 | 0.002 | 23.06 |
| resume remote, in the grace period, R | 5 | 0.001 | 0.001 | - |
| resume local, nothing alive | 0 | 0.001 | 0.001 | 0.03 |
| resume local, nothing alive | 2 | 0.001 | 0.002 | 2.03 |
| resume local, nothing alive | 5 | 0.002 | 0.002 | 5.00 |
| resume local, background | 0 | 0.001 | 0.001 | 0.09 |
| resume local, background, R | 0 | 0.001 | 0.001 | - |
| resume local, background | 2 | 0.001 | 0.002 | 6.11 |
| resume local, background, R | 2 | 0.002 | 0.003 | - |
| resume local, background | 5 | 0.001 | 0.002 | 5.00 |
| read local transcript 2 MiB | 0 | 0.003 | 0.004 | - |

**Criterion of task 5.3 (return < 50 ms): met.** The worst return of all the rows is 0.007 s (create remote, without delay). Before, with delay, the same operations blocked between 2.03 s and 23.07 s (median).

Notes:
- "Resume local, background" with 5 s of delay does not pause, same as before: `claude agents` reaches its 5 s cap and the query counts as failed, so there is no ", R" row.
- The times until the callback reproduce the blocking times of before, as expected: the work is the same, only it no longer happens inside the call.
- A single run (5 repetitions per case); `ert` reported 2 of 2 tests as expected in 671 s.
