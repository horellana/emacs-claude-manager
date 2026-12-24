# Design

## Context

See proposal.md (Why). `dev` and `main` require the check `test (31.1)` with `strict: true`. The `test` job is a matrix with a single entry (`emacs: ['31.1']`).

## Goals / Non-Goals

**Goals:**
- That a PR that only touches `openspec/` does not run the suite, stays mergeable and is validated with the OpenSpec CLI.

**Non-Goals:**
- A general path filter (docs, README).

## Decisions

**D1. Do not use `paths-ignore` in the trigger.** If the workflow does not run, the required check `test (31.1)` never reports and the PR stays blocked waiting for it.

**D2. Skip the steps, not the job.** A matrix job skipped with `if:` at job level reports its name unexpanded (`test (${{ matrix.emacs }})`), and that does not match the required check. That is why the `test` job always runs: it does the checkout and then each step carries `if: needs.changes.outputs.tests == 'true'`. When there is nothing to test, the job ends in green in seconds.
- Rejected alternative: removing the matrix to be able to skip the whole job. Rejected because it would change the name of the check.

**D3. The decision lives in a testable script.** `.github/scripts/ci-changes` reads paths on stdin and prints `tests=true|false` and `openspec=true|false`, in the `$GITHUB_OUTPUT` format. On an empty list or a path without a name it answers `true` to both (fail-safe: rather test too much than too little). It is tested with ERT just like `check-skips`.

**D4. The PR's files come from the merge commit.** In `pull_request`, the checkout is `refs/pull/N/merge`, and its first parent is the tip of the base. `git diff --name-only --no-renames HEAD^1 HEAD` with `fetch-depth: 2` gives exactly what the PR changes when merged. `--no-renames` also lists the source path, so moving a code file into `openspec/` counts as touching code. In `workflow_dispatch` there is no base, so everything runs.

**D5. The `openspec` job is optional for now.** It uses Node 22 (the CLI asks for `>=22.20.0`) with `actions/setup-node` pinned by SHA, and `npm install -g @fission-ai/openspec@2.4.1` with the exact version, the same one used locally. Making it required in branch protection is the user's decision.

## Risks / Trade-offs

- [A PR mixes `openspec/` and code, and someone assumes the tests were skipped] → Any path outside `openspec/` activates the tests (D3); the script's tests cover it.
- [The CLI published on npm changes behavior] → Exact version pinned, and updated by hand together with the Guix one.
