# Proposal

## Why

The README has about 1000 lines and the installation starts at line 255. A third of it is development, benchmarks and upgrades between versions that were never released. Someone who arrives does not find out why they would use this package instead of an alternative, nor how to try it, without reading a manual.

## What Changes

- The README opens with what the package is for and how it differs from the alternatives, followed by requirements, installation and first steps. It stays under 250 lines.
- The reference moves to `docs/` without losing content: use of the panel, remote sessions, how it works and its security, upgrading, and development.
- The README links to each of those documents.

## Capabilities

### New Capabilities

None.

### Modified Capabilities

None. No behavior changes (`skip_specs`).

## Impact

- `README.md` and new files in `docs/`.
- Links to README sections from outside the repository stop pointing to the moved text.
- `.github/scripts/ci-changes` is not touched: a PR of documentation still runs the tests.
