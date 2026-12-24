# Tasks

## 1. Changes script (D3, D4)

- [x] 1.1 Write the tests of `.github/scripts/ci-changes` in `test/claude-manager-ci-changes-test.el` and see them fail because the script is missing. Cases:
  - only `openspec/…` → `tests=false`, `openspec=true`;
  - only code → `tests=true`, `openspec=false`;
  - mix → both `true`;
  - empty list → both `true`;
  - a path `openspec` without slash or `openspecx/…` counts as code;
  - interspersed blank lines do not count.
- [x] 1.2 Implement `.github/scripts/ci-changes` and verify that the tests of 1.1 pass with `make test`.

## 2. Workflow (D1, D2, D4, D5)

- [x] 2.1 Add the `changes` job and condition the steps of the `test (31.1)` job on `needs.changes.outputs.tests`. The check is still called `test (31.1)`. It is verified with `actionlint` if available and with the PR: in this PR, which touches code, the whole suite runs.
- [x] 2.2 Add the `openspec` job (Node with `setup-node` pinned by SHA, `@fission-ai/openspec@2.4.1`, `openspec validate --all --strict --no-interactive`), conditioned on `needs.changes.outputs.openspec`. It is verified with the PR: this PR touches `openspec/`, so the job runs and passes.
- [x] 2.3 Document in the CI section of `README.md` that PRs that only touch `openspec/` do not run the suite and are validated with OpenSpec. It is verified with the review of the diff.

## 3. Integration

- [x] 3.1 Check with a test PR that only touches `openspec/` (throwaway branch, without merging) that `test (31.1)` ends in green in less than 1 min without running the suite, that `openspec` runs, and that the PR stays mergeable. It is verified with the run linked in the PR.

## Workflow follow-up

- With the user's explicit approval, decide whether `openspec` becomes a required check on `dev` and `main`.
- Archive the change when the PR is merged.
