# Proposal

## Why

No automatic check blocks a PR to `dev` or `main`: the suite (`make compile && make lint && make test`) only runs on the author's machine, with Guix's Emacs 31.1. Besides, the package declared `Package-Requires: ((emacs "30.1") ...)` without ever having tested it; the first CI run showed that `make lint` fails on 30.1, and the user decided to support only Emacs 31.x. A GitHub Actions workflow on each PR closes the gap.

## What Changes

- New workflow `.github/workflows/ci.yml` that runs on `pull_request` to `dev` and `main` (plus `workflow_dispatch`), with a `test` job in a matrix over Emacs 31.1 (one entry, so that versions can be added without renaming the check).
- Each job runs, in order: check that it is not running as root, `make compile`, `make lint`, `make test` and a verification that the skipped tests are all in an allowed list.
- The allowed list contains only two tests: the real ssh host one (`claude-manager-real-host-preflight-and-remote-events-reach-the-local-server`) and T28 (`claude-manager-host-eat-nw-height-changes-are-followed-with-the-old-package-loaded-and-in-use`).
- Hardening of the workflow: `permissions: contents: read`, actions pinned by SHA, `timeout-minutes` per job, `persist-credentials: false` and `concurrency` that cancels the previous run of the same PR.
- Branch protection of `dev` and `main` (required check, branch up to date) is documented as a `gh api` command; it is applied only with the user's explicit approval.
- **BREAKING**: `Package-Requires` goes up from Emacs 30.1 to 31.1, and the README reflects it.

## Capabilities

### New Capabilities

None. CI is repository tooling and does not change the package's behavior; the change declares `skip_specs: true`.

### Modified Capabilities

None.

## Impact

- New files: `.github/workflows/ci.yml` and, if needed, a small script for the skip verification.
- Possible tweaks in `Makefile` or README (development / CI section).
- `claude-manager.el`: `Package-Requires` becomes `(emacs "31.1")`.
- GitHub configuration: branch protection on `dev` and `main` (manual, with approval).
- No secrets or API keys: CI never runs the real `claude` (the harness uses a stub).
