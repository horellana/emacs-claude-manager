# Tasks

## 1. Check that it is viable on GitHub

- [x] 1.1 Confirm with the author whether the patch can be published in this repo, and note the answer in `design.md`. If it can, add it to `bench/` with its note of origin; if not, adjust decision 4 to use unpatched Emacs PGTK.
- [x] 1.2 On a test branch, compile that Emacs in GitHub Actions, cache it, restore it and open with it a 3840x2128 window in a headless `sway`. Verify with a screenshot, and note in `design.md` the compile time, the restore time and the cache size. If compiling exceeds 30 minutes, stop and propose plan B.
- [x] 1.3 With the minimal benchmark, compare `main` with itself at least 5 times in CI. Note the spread of each scenario and the chosen margin in `design.md`. If the noise does not let the loss of batching be seen, stop and review the design.

## 2. The benchmark in the repo

- [x] 2.1 Add to `bench/` the fake program, the loading of the package from a given tree and the measurements of the scenarios (decision 2). Verify that each scenario gives CPU, reads and draws per second, and that no processes remain on finishing, also if it is interrupted.
- [x] 2.2 Add the alternating comparison of two trees, with the discarding of invalid rounds (decisions 1 and 3). Verify with tests, without a screen and with simulated measurements: the median and the spread, an invalid round that is repeated, a broken benchmark that fails and a worsening that is flagged.
- [x] 2.3 Add `bench/manifest.scm` and a `Makefile` target that compares the current tree with a git reference. Verify locally that it detects the loss of batching, with the default interval set to `nil`, and that comparing a tree with itself flags nothing.
- [x] 2.4 Add the search for the commit with `git bisect run` (decision 9), with a `Makefile` target, and the `bench.py` option to exit with an error if there is a regression (decision 7). Verify with tests, in a temporary repo and with simulated measurements: it finds the commit; it ignores those that do not touch the sources; it skips one that does not compile; it uses the cutoff at half; it distinguishes culprit from suspect; and it leaves intact the `HEAD` and the changes of whoever launches it. Verify locally, with real measurements and a branch with batching removed in an intermediate commit, that it points at that commit.
- [x] 2.5 Document in `README.md` how to measure locally, how long it takes, how to read the table and how to search for a regression. Verify that the documented commands work as written.

## 3. CI integration

- [x] 3.1 Add `.github/workflows/bench.yml` (decision 7): weekly cron and manual run with optional base, Emacs cache, comparison with the last good base, event benchmarks and search for the commit if there is a regression. Verify on a test branch: it publishes the table; it ends without measuring if the sources do not change; a provoked regression makes the job fail and the summary names the commit; and a broken benchmark is told apart from a regression. Verify that it does not run on pull requests. The choice of the base from the history is tested separately, because the cron only runs from `main`.
- [x] 3.2 Explain in `README.md`, under "Continuous integration", when it runs, what to do if it fails, how to set the first base or accept a worsening, and how to launch it by hand before a step to production.
- [x] 3.3 Run `nice -n 20 make compile`, `lint` and `test` inside `guix shell --pure -m manifest.scm` and verify that they pass and that `test (31.1)` does not change.
