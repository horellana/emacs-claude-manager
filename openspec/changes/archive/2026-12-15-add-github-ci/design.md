# Design

## Context

- Locally the checks run with `guix shell --pure -m manifest.scm -- make …`. The Lisp dependencies (eat, transient) arrive through `EMACSLOADPATH`, not through `package.el`. `make` starts Emacs with `-Q`, so `package-initialize` does not run.
- The manifest does not pin channels (there is no `channels.scm`). Today it resolves Emacs 31.1, transient 0.13.8 and eat 0.9.4.
- The tests use real binaries found with `executable-find`: jq, emacsclient, base64, timeout, nc (`-U`, OpenBSD variant), ssh, script and perl. Three tests are skipped if the user is root.
- `claude` is never really run: the harness puts a stub in `PATH`.
- ERT in batch prints a summary with a line `  SKIPPED  <name>` for each skipped test. I checked it with the real ssh test.
- The repo is public and `dev` and `main` have no branch protection.

## Goals / Non-Goals

**Goals:**
- A required check per Emacs version that reproduces `make compile && make lint && make test`.
- That an unexpected skip or a run as root count as a failure, not as green.

**Non-Goals:**
- Reproducing the local Guix environment bit for bit.
- Running the `:ssh` tests (they ask for a real host) or `:bench`.
- Installing claude-code.el for T28.
- Testing Emacs snapshot.
- Publishing packages or deploying anything.

## Decisions

### D1. Environment: `setup-emacs` + apt, not Guix or a container

`purcell/setup-emacs` is used to install Emacs, apt for the tools and `package.el` against GNU ELPA and NonGNU ELPA for the Lisp dependencies.

- **Guix on the runner:** it is slow when cold and hard to cache, because the store lives in `/gnu/store` and depends on the daemon's database. Nor does it give an exact Emacs version without pinning a Guix commit.
- **Container:** it runs as root by default, which would skip three more tests, and forces maintaining an image.
- **Accepted cost:** the CI dependencies drift from the local manifest.

### D2. Matrix: only Emacs 31.1

- **31.1** is the minimum version of `Package-Requires` and the one used locally.
- 30.1 was dropped after the first run: its checkdoc requires docstrings in the imperative and `make lint` fails. The user decided to support only 31.x instead of adapting the code.
- The matrix is kept with one entry so that the check is called `test (31.1)` and adding versions does not change its name.
- `fail-fast: false`, so that a failure in one version does not hide the result of the other.

### D3. Lisp dependencies

- **eat:** installed from NonGNU ELPA into a workspace directory.
- **transient:** the most recent from GNU ELPA (with its NonGNU ELPA dependencies). Since transient ships with Emacs, `package-install` by name does nothing; the archive descriptor is installed, `(cadr (assq 'transient package-archive-contents))`.

The directories of the installed packages are exported in `EMACSLOADPATH`, ending in `:` to keep the standard load-path. That way the `Makefile` and `-Q` stay as they are.

Rejected alternative: adding `package-initialize` to the `Makefile`. It would change the local environment too.

### D4. System tools (apt)

`jq`, `netcat-openbsd`, `openssh-client`, `bsdutils` (`script`) and `perl`. coreutils, procps and make already come in `ubuntu-latest`.

A previous step checks with `command -v` that all of them exist, so that an absence fails with a clear message and not as a strange test.

It has to be verified that the `emacsclient` of setup-emacs is in `PATH`.

### D5. One job per version, steps in order

The order is:

1. `id -u` different from 0.
2. `make compile`.
3. `make lint`.
4. `make test`, with the output saved to a file with `tee`.
5. Skip verification.

There are no separate jobs for compile, lint and test, because they would repeat the installation. Nor is there a previous `test-unit`, because `test` already includes it.

### D6. Skip allowlist

A script in `.github/` (shell or awk) extracts the names from the `SKIPPED` lines of the ERT summary. It fails if any is not in the list:

- `claude-manager-real-host-preflight-and-remote-events-reach-the-local-server`
- `claude-manager-host-eat-nw-height-changes-are-followed-with-the-old-package-loaded-and-in-use`

A list of names is used and not a count, because a count lets through a test that starts being skipped while another stops being skipped.

### D7. Triggers

- `pull_request` with `branches: [dev, main]`. It tests the PR's merge commit.
- `workflow_dispatch`, to launch it by hand.
- `concurrency: ci-${{ github.ref }}` with `cancel-in-progress: true`.
- No `push`: branch protection requires "branches up to date", which covers the case of an outdated base.
- Never `pull_request_target`: PRs from forks run with a read-only token and without secrets.

### D8. Security

- `permissions: contents: read` at workflow level.
- All actions pinned by commit SHA, with the version in a comment.
- `actions/checkout` with `persist-credentials: false`.
- `timeout-minutes: 20` per job.
- No secrets.

### D9. Branch protection

The required check is `test (31.1)` on `dev` and `main`, with `strict: true` (branch up to date).

`tasks.md` leaves the exact `gh api` command. It is only run with the user's explicit approval, after the workflow has run green at least once, because GitHub only offers as required the checks it already knows.

The job and matrix name are a contract: if they are renamed, the protection stays waiting for a check that no longer exists.

## Risks / Trade-offs

- [Raising the minimum to 31.1 leaves out whoever uses Emacs 30.] → Explicit decision of the user; it is marked as BREAKING in the proposal.
- [The CI dependencies drift from the local Guix.] → The 31.1 job follows the local environment closely. If a drift bothers, the eat version can be pinned.
- [Time-sensitive tests (processes, sockets, nc) can fail intermittently on shared runners.] → An intermittent failure is treated as a test bug. No automatic retries are added.
- [Actions pinned by SHA do not receive patches on their own.] → Manual update, or with Dependabot for `github-actions` if wanted later.
- [The ERT format for `SKIPPED` could change between versions.] → The script also fails if it does not find the `Ran N tests` line, so as not to pass silently.

## Migration Plan

1. Merge the workflow into `dev` through a PR. That same PR already runs the CI.
2. After a green run, and with the user's approval, enable the protection on `dev` and `main`.
3. Rollback: delete or disable the workflow and remove the protection with `gh api -X DELETE …/protection`.

## Resolved Questions

- Emacs 30.1 ships transient 0.7.2.2 (`lisp/transient.el` of the tag `emacs-30.1`). It no longer applies: the minimum went to 31.1. The workflow prints `emacs-version`, `transient-version` and the eat version in a diagnostic step, so that each run leaves a record.
- `purcell/nix-emacs-ci` offers `emacs-30-1` and `emacs-31-1`, both usable from `setup-emacs`.
