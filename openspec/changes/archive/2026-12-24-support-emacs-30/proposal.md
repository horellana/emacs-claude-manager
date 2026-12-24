# Proposal

## Why

The package requires Emacs 31.1, which leaves out whoever still uses Emacs 30. Support for 30.1 was dropped in `add-github-ci` only because its `checkdoc` complains about the style of some docstrings, not because the code failed. On 2026-12-24 the package compiled without warnings on Emacs 30.2 and the whole suite passed (1304 tests, 0 unexpected, the 2 usual skips).

## What Changes

- The minimum in `Package-Requires` goes down from Emacs 31.1 to 30.1.
- CI compiles and tests also on Emacs 30.1. The linter runs only on 31.1.
- The documentation states the new minimum.

## Capabilities

### New Capabilities

None.

### Modified Capabilities

None. The behavior does not change (`skip_specs`).

## Impact

- `claude-manager.el`: header.
- `.github/workflows/ci.yml`: one more entry in the matrix, so there is a new check, `test (30.1)`. The required one, `test (31.1)`, keeps its name.
- `README.md` and `docs/development.md`.
