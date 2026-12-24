# Design

## Context

The benchmark exists as loose scripts, used on 2026-12-23 for `batch-idle-terminal-output`. What was learned there shapes the design:

- The noise between identical rounds reached about 9 CPU points. Alternating the variants on the same machine gave clear differences.
- A round can be invalid without it being noticed: one variant left the fake process at 10 reads per second instead of 20, and its numbers looked good.
- The cost grows with the history, also in hidden sessions (3.2 % without history, 25.3 % with 5000 lines, without batching).

From GitHub (documentation consulted on 2026-12-23): the standard runner of a public repo has 4 CPUs and 16 GB. The cache is 10 GB per repo and deletes what nobody uses in 7 days. A cache created in a pull request can only be read by that same pull request; one created on `main` is read by all of them.

`make test-bench` has four benchmarks of waiting time and event delivery. One alone takes more than 90 s, because it simulates slow hosts.

## Goals / Non-Goals

**Goals:**
- Detect that a change makes drawing, processing output or typing more expensive, and find which commit it was.
- The same measurement in CI and on a developer's machine.

**Non-Goals:**
- An absolute CPU number that holds across machines.
- Measuring the real Claude Code, or remote sessions.
- Measuring the panel, the hooks or the helper processes. The benchmark only loads the session terminal (`claude-manager-host-eat`); of the events, their delivery is measured.
- Blocking or delaying merges.
- Running the test suite with the patched Emacs.

## Decisions

1. **Compare two trees, not against a fixed threshold.** CI machines vary between runs. The same job measures the base and the new version alternating rounds (A B, B A, …), each in its own Emacs. The median of the per-round difference is published, with minimum and maximum. The benchmark is always that of the commit being run and only the package sources change, so it works even if the base does not have the benchmark or a new option.

2. **Scenarios.**

   | Scenario | What it detects |
   |---|---|
   | 1 visible terminal, animated 20 times per second | Cost of drawing |
   | 4 terminals, 1 visible | Usual case |
   | 1 hidden with 5000 lines of history | Cost that grows with the history |
   | Everything quiet | Background work that should not exist |
   | Echo of a key after idling and while typing continuously | Slowness while typing |

   The two event delivery benchmarks of `make test-bench` are added. The ones for waiting on create or resume remain manual, because of their duration.

3. **Discard invalid rounds.** Each round checks that the fake process wrote at its pace, that the terminal shows the frame and that the window measures what was asked for. If not, the round is repeated, and if it is repeated too many times, the job fails because the benchmark is broken. A broken benchmark and a regression are reported differently.

   A very large regression also produces invalid rounds: Emacs cannot keep up and the fake program slows down. For that reason, if the limit is exhausted and all invalid rounds failed on the new version, the base is measured once more. If it fails, the machine is to blame and it is a broken benchmark. If it goes well, the result is another one: "la versión nueva no se puede medir, posible regresión" (the new version cannot be measured, possible regression), with its own exit code. The job fails and does not search for the commit, because the others could not be measured either. The echoes are waited for several seconds, so that a slow one counts as slow and not as lost.

4. **Emacs PGTK with the patch, compiled in CI and cached.** The repo stores the patch (4.7 KB), and the workflow, the version and the sha256 of the Emacs source code. It is compiled without native compilation (on `ubuntu-26.04`, on 2026-12-23: 1 min 50 s to compile and 1 s to restore the cache, which takes 64 MB), with the dependencies from `apt`, like the rest of CI, which does not use Guix. The cache key comes from the patch, the version, the options and the runner image. With one run per week, the cache may have been deleted; then it is compiled again, about 2 minutes. Rejected alternatives:
   - The binary in git: 338 MB, more than the limit of 100 MB per file, and linked to `/gnu/store`, 2.2 GB with its dependencies.
   - A binary in a *release*: it remains as plan B if compiling takes too long. It requires also publishing its sources (GPL).
   - Guix in CI: it would download or compile more than 2 GB.

5. **Headless compositor: `weston` with the *headless* backend and software GL** (`--renderer=gl`, `LIBGL_ALWAYS_SOFTWARE=1`), the same in CI and locally. The first idea was `sway` with software drawing, assuming that the compositor does not change the comparison. Measured on 2026-12-23, it does change it:
   - Locally, a visible terminal uses 84 % of one core with `sway` and `pixman`, and 7.5 % with `sway` and GL. `pixman` probably retains the window buffer and GTK copies the whole window on each frame; it has not been checked.
   - In CI, with `pixman`, the 4-terminal scenario saturates one core with and without batching, so it distinguishes nothing.
   - `sway` with GL does not start in CI, because it requires a DRM render node. `weston` does not need it.
   - `weston` and `sway` with GL give the same locally: 20 frames presented per second and 41 % CPU without batching (35 % with `weston` and software GL).

6. **Locally, with Guix.** `bench/manifest.scm` provides `weston`, Python, the font and the patched Emacs, defined next to the patch. Nothing is added to `manifest.scm`, so as not to burden the test environment. Another Emacs can also be passed with `EMACS=`.

7. **Once a week, not on each pull request** (author's decision, 2026-12-23). `bench.yml` runs on Mondays on `main` and by hand, so it adds no wait to the step to production. It has read-only permission and publishes the table in the summary.
   - **Base:** the commit of the last run on `main` that ended well, read from the GitHub Actions history (permission `actions: read`). There is no state of our own to keep. Comparing with "7 days ago" would accept an unfixed regression the following week.
   - **With no changes** in the package sources since the base, it ends well without measuring.
   - **With a regression, the job fails.** It blocks nothing and it is what warns. Since the base does not advance, it will keep failing until it is fixed.
   - **Accepting a worsening, or setting the first base:** a manual run on `main` that uses that same commit as base. On ending well it becomes the base.
   - **The base has to be an ancestor** of the measured commit. If not, the search would not have a stretch of history to go through.
   - **Event delivery also makes the job fail** if its p99 reaches 50 ms or if either of its two measurements is missing. In CI it gave 0.05 to 0.11 ms.
   - `bench.py` still exits with 0 even if there are worsenings, for local use. An option makes it fail, with a code different from the broken benchmark one.

8. **The margin is decided with data.** Measured on 2026-12-23 in CI (task 1.3), with `main` against itself in 6 runs and against `main` without batching in 2, each of 6 rounds and on its own runner:

   | Scenario | Same: medians | Same: single rounds | Without batching: medians | Margin |
   |---|---|---|---|---|
   | 1 visible | -0.09 to +0.16 | -0.33 to +0.59 | +8.9 and +12.9 | 1 point |
   | 4, 1 visible | -0.23 to +0.13 | -0.91 to +0.78 | +9.0 and +12.6 | 1 point |
   | 1 hidden, 5000 lines | -0.02 to +0.26 | -0.69 to +0.72 | +6.5 and +7.7 | 1 point |
   | Everything quiet | 0.00 | 0.00 | 0.00 | 0.5 points |
   | Echo after idling | -0.10 to +0.23 ms | -0.27 to +0.50 ms | +0.07 and -0.24 ms | 1 ms |
   | Continuous echo | -0.10 to +0.06 ms | -0.31 to +0.18 ms | -0.04 and +0.03 ms | 1 ms |

   Each margin stays above the worst single round between equal versions. A run of 6 rounds took about 9 min 20 s, including the preparation.

   The margins hold for CI. A laptop with other things running is noisier: locally, a single round reached 3.5 points of difference between equal versions. There it is worth looking at the minimum and maximum too. In the final check locally, `HEAD` against itself with 6 rounds flagged nothing (medians from -0.4 to 0.0 points and from -0.1 to +0.3 ms), but there were single rounds of 2.5 points and, in the echo after idling, of 5.9 ms.

9. **Search for the commit with `git bisect run`.** It starts on its own if there is a regression, and locally with a `Makefile` target that receives the good commit and the bad one.
   - It only tests commits that touch the package sources: `:(glob)*.el`, because a bare `*.el` also includes those in `test/`.
   - Each step compares the commit with its common ancestor with the good base. In a linear history it is the base itself. On a branch created before it, this prevents it from looking bad just for not having a later improvement. Only the scenario that worsened most relative to its margin is measured, and the commit is bad if it loses at least half of what the new version lost. That cutoff is far from both extremes and withstands noise better than the margin.
   - A commit that does not compile or that cannot be measured is skipped (code 125), but first a measurement that already went well is repeated. If that one also fails, the benchmark is broken and the search is aborted without pointing at anyone.
   - If git cannot decide, because only skipped commits or none remain, it gives the list of candidates or a "no concluyente" (inconclusive).
   - On finishing, it compares the found commit with its parent. If the difference is confirmed, it gives it as the culprit; if not, as a suspect. If it is a merge, it has to be confirmed against all its parents: against only one, the difference includes everything the other branch brings.
   - It works in a temporary clone, so as not to move the `HEAD` or the uncommitted changes of whoever launches it.
   - If the search fails, the job reports the regression anyway.

   With 20 commits, which is what went into `main` in the week before 2026-12-23, it is about 5 steps. In CI, on 2026-12-23, with batching removed in an intermediate commit out of 7, the search pointed at that commit in both runs, with about 90 s per step and 19 minutes of job in total. Rejected alternative: measuring all the commits of the week, which costs more and does not give a clearer result.

## Risks / Trade-offs

- [CI noise hides small regressions] → Accepted. The target is the large ones, such as losing batching (from 13 % to 42 %). The rest is measured locally.
- [The patch was written with an LLM and its author marked it "solo para uso local" (for local use only); this repo is public] → The author authorized publishing it here on 2026-12-23 (task 1.1). It is in `bench/pgtk-damage.patch`, with its origin, the GNU Emacs license (GPL 3 or later) and a note: do not send to GNU Emacs, which does not accept LLM-generated code.
- [The patch stops applying on a new version of Emacs] → The compilation fails visibly. There is no silent fallback to an unpatched Emacs.
- [A regression reaches production and is seen up to a week later] → Accepted so as not to delay merges. Before a delicate step it can be launched by hand.
- [Several regressions at once] → The search finds one per run. On fixing it, the next run points at the other.
- [Many small regressions stay below the margin and pass into the base] → Accepted. Comparing by hand with an old base shows them together.
- [The benchmark uses internal functions of `claude-manager-host-eat`; if they change, the old base cannot be measured] → "banco roto" (broken benchmark) comes out. The benchmark is adapted and a new base is set by hand.
- [Noise misleads a step of the search] → The cutoff at half and the final check with the parent. A suspect is not presented as the culprit.
- [GitHub disables the crons of a public repo after 60 days without activity] → It is reactivated by hand. Without commits there are no regressions to look for either.

## Migration Plan

It does not affect users. To go back it is enough to delete the workflow.
