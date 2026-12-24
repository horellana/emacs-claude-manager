# Proposal

## Why

`batch-idle-terminal-output` lowered Emacs CPU a lot, and nothing would warn if a later change spoiled it. The measurements were made by hand with scripts that are not in the repo, and the benchmarks that already exist (`make test-bench`) do not run in CI.

## What Changes

- The measurement benchmark moves into the repo: a graphical Emacs in a headless compositor, at 3840x2128, with a fake program that animates the terminal.
- A command compares two versions of the code on the same machine, alternating rounds, and gives the difference with its spread.
- A new workflow runs it once a week on `main`, and by hand, and compares with the last commit that went well. It does not run on pull requests, so as not to make the step to production slower.
- If there is a regression, the workflow searches with `git bisect` for the commit that introduced it and fails to warn. The same search can be launched locally.
- CI uses an Emacs PGTK compiled with the screen damage patch, which is stored in the repo. The binary is not: it is compiled and stays in the GitHub cache.
- The normal suite keeps using the unpatched Emacs, which is the one any user has.

## Capabilities

### New Capabilities

None. The change does not alter the package's behavior, only its development tools (`skip_specs: true`).

### Modified Capabilities

None.

## Impact

- New: `bench/` directory, `.github/workflows/bench.yml` and targets in the `Makefile` to measure and to search for a regression.
- `README.md`: how to measure and how to read the result.
- The required check `test (31.1)` does not change.
- CI consumption: one job per week, plus the search if there is a regression and an Emacs compilation when it is missing from the cache.
- Depends on `batch-idle-terminal-output`.
