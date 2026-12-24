# Proposal

## Why

The package has no release: the repository has no tags, so nobody can install or cite a known version. It also lacks the `URL` header, which `package.el` shows as the home page and package archives expect.

## What Changes

- `claude-manager.el` declares its `URL`.
- New `.elpaignore`, so that installing the package compiles only the package. Without it, Emacs also tries to compile the tests, the benchmarks and the screenshot script, and reports 60 failures.
- The tag `v0.1.0` marks the first version, on `main`, with the changes already merged there: Emacs 30, the shorter README and the mode line indicator. `Version` already is `0.1.0`.

## Capabilities

### New Capabilities

None.

### Modified Capabilities

None. No behavior changes (`skip_specs`).

## Impact

- `claude-manager.el`: headers.
- A tag is hard to take back once someone has downloaded it. If something is wrong, it is corrected with `v0.1.1`, not by moving the tag.
- Out of scope: publishing in MELPA or another package archive.
