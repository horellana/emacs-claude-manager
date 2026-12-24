# Proposal

## Why

A remote session on the Mac looks garbled inside eat: the text piles up in the first rows and overwrites other lines. The cause is a bug in eat 0.9.4. The CUP sequence allows omitting the column: `ESC[50H` means "row 50, column 1". eat takes that only number as the column and leaves the cursor in row 1. The `claude` on the Mac uses that short form; the local one, in the tests done, always sends row and column, and that is why it looks fine.

It was checked in three ways: in an isolated eat, `ESC[5H` leads to row 1, column 5; the garbling was reproduced over ssh with the `claude` on the Mac; and when replaying the same bytes with `ESC[nH` changed to `ESC[n;1H`, the screen comes out right.

This change replaces `session-tui-fullscreen`, which assumed that the Mac was drawing inline because it did not have `tui` configured. That premise was false: the `claude` on the Mac enters the alternate screen without `tui` too, and it gets garbled just the same with the option and without it.

## What Changes

- The terminal of each session, local or remote, correctly interprets cursor position sequences that carry only the row (`ESC[nH` and `ESC[nf`), also when they arrive split between two reads from the process.
- It only affects claude-manager session buffers. The user's other eat terminals do not change.
- The option `claude-manager-tui`, which was never published, is removed.

## Capabilities

### New Capabilities

### Modified Capabilities
- `session-terminal`: new requirement "Cursor position with only the row".

## Impact

- Code: `claude-manager-host-eat.el`.
- Tests: `test/claude-manager-host-eat-test.el` and, if needed, its test programs in `test/bin/`.
- Docs: none; there are no new options or keys.
