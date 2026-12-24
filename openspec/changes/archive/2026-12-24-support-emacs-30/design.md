# Design

## Context

The decision D2 of `add-github-ci` left the matrix with a single entry and named so that versions could be added. The local environment (`manifest.scm`) uses Emacs 31.1.

## Goals / Non-Goals

**Goals:** the declared minimum is the version that CI tests.

**Non-Goals:** supporting Emacs 29 or earlier; changing the version of the local environment or of the benchmarks.

## Decisions

1. **Minimum 30.1, tested in CI with exactly 30.1.** Testing 30.2 would leave the declared minimum unverified.
2. **`make lint` only on 31.1.** The `checkdoc` of Emacs 30 gives 17 complaints that the one of 31 no longer gives ("Probably \"runs\" should be imperative"). Rewriting docstrings for an old linter adds nothing to the user.
   - Rejected: turning off the verb check in the `Makefile`, which would also turn it off on 31.1.
3. **The first entry of the matrix is still 31.1**, so that the required check does not change.

## Risks / Trade-offs

- [`test (30.1)` is not required by branch protection, so a PR could be merged with it red] → Requiring it is a setting of the repository, which its owner has to decide. Until then, whoever merges looks at both.
- [A future change uses something only Emacs 31 has] → `make compile` treats warnings as errors, and an unknown function gives one on 30.1.
