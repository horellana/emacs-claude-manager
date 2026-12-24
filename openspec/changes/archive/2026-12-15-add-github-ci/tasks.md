# Tasks

## 1. Skip verification

- [x] 1.1 Write `.github/scripts/check-skips` (D6). It receives the output of `make test` and the allowlist, extracts the names from the `  SKIPPED  <name>` lines and fails if:
  - a skip outside the list appears, or
  - the `Ran N tests` line is missing.

  It is verified with ERT tests in `test/claude-manager-ci-skips-test.el`, over output fixtures in `test/fixtures/ci/`, which cover:
  - no skips;
  - only allowed skips;
  - a skip that is not allowed;
  - output without summary (fails);
  - an allowed name that is a prefix of another that is not allowed (fails).
- [x] 1.2 Create the allowlist `.github/ci-allowed-skips` with the two names of D6. It is verified by running the script against the real output of `make test` locally: it exits with 0.

## 2. Workflow

- [x] 2.1 Check which transient version Emacs 30.1 ships (D3) and record it in `design.md`. Result: 0.7.2.2; it became moot when the minimum was raised to 31.1 (D2).
- [x] 2.2 Write `.github/workflows/ci.yml` according to D1–D8:
  - triggers `pull_request` to `dev` and `main`, and `workflow_dispatch`;
  - `concurrency`;
  - `permissions: contents: read`;
  - matrix with only 31.1 and `fail-fast: false`;
  - actions pinned by SHA with the version in a comment;
  - `persist-credentials: false` and `timeout-minutes: 20`;
  - apt installation and check with `command -v`;
  - Lisp dependencies in `EMACSLOADPATH`;
  - steps: `id -u` different from 0, `make compile`, `make lint`, `make test | tee` and `check-skips`.

  It is verified with `actionlint`, if available, and with the review of the diff.
- [x] 2.3 Document in `README.md` (development section) what the CI runs, with which Emacs versions, the skip allowlist and how to add an allowed skip. It is verified with the review of the README diff.
- [x] 2.4 Raise `Package-Requires` to Emacs 31.1, remove 30.1 from the matrix and update README (D2). It is verified with `actionlint` and with `make compile && make lint && make test`.

## 3. Integration

- [x] 3.1 Open the PR to `dev` and confirm that `test (31.1)` runs and ends in green. It is verified with the green check of the PR.
- [x] 3.2 Check that the CI detects failures. On a throwaway branch, without merging:
  - a broken test makes the job fail;
  - a new skip that is not allowed makes `check-skips` fail.

  It is verified with the two red runs, linked in the PR.
- [x] 3.3 With the user's explicit approval, enable the protection of `dev` and `main` (D9):

  ```
  gh api -X PUT repos/horellana/emacs-claude-manager/branches/<branch>/protection \
    -H "Accept: application/vnd.github+json" \
    --input - <<'EOF'
  {"required_status_checks":{"strict":true,"contexts":["test (31.1)"]},
   "enforce_admins":false,"required_pull_request_reviews":null,"restrictions":null}
  EOF
  ```

  It is verified with `gh api repos/horellana/emacs-claude-manager/branches/<branch>/protection`, which shows the two checks and `strict: true`.

## Workflow follow-up

- Archive the change when the PR is merged into `dev` and `main`.
