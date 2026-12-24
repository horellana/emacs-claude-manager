# Proposal

## Why

The CI runs the whole suite (~10 min) on each PR, even if the PR only touches OpenSpec artifacts (e.g. #32, which only adds `openspec/changes/speed-up-ci-tests/`). Those PRs cannot break the package, but they can leave invalid artifacts, and today nothing validates them in CI.

## What Changes

- A script `.github/scripts/ci-changes` that receives the list of changed files on stdin and answers whether the tests have to run (some file outside `openspec/`) and whether OpenSpec has to be validated (some file under `openspec/`). With an empty list it answers yes to both: when in doubt, test.
- A `changes` job in `.github/workflows/ci.yml` that computes the PR's files (`git diff --name-only --no-renames` between the base and the merge commit) and exposes the two answers. In `workflow_dispatch` everything always runs.
- The `test (31.1)` job stops installing, compiling and testing when the PR only touches `openspec/`. The job still exists and ends in green, so that the required check `test (31.1)` of the protection of `dev` and `main` reports and the PR can be merged.
- A new `openspec` job that, when the PR touches `openspec/`, installs the OpenSpec CLI (pinned version) and runs `openspec validate --all --strict --no-interactive`.

Out of scope: skipping tests on PRs that only touch `README.md` or other documentation, and making the `openspec` check required in branch protection (it requires the user's explicit approval; it is left as follow-up).

## Capabilities

### New Capabilities

None.

### Modified Capabilities

None. It is repository tooling and does not change the package's behavior; the change declares `skip_specs: true`.

## Impact

- `.github/workflows/ci.yml`: `changes` job, condition on the steps of `test`, `openspec` job.
- New `.github/scripts/ci-changes` and its tests in `test/claude-manager-ci-changes-test.el`.
- No secrets; the OpenSpec CLI is installed from npm with a pinned version and Node with `actions/setup-node` pinned by SHA.
