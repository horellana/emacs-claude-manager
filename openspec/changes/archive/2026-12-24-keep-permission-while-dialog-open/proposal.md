# Proposal

## Why

The row can say WORKING while Claude Code is blocked on a dialog, in two cases:

- Claude Code runs several read-only tools of one conversation at once. If one waits for a permission and another ends, the end of the second clears the warning. If that happens after the only reminder of Claude Code, about 6 s after the dialog opens, nothing brings it back. Reproduced with Claude Code 2.1.355.
- An MCP server opens a form, or asks to open an address. The package ignores those events.

## What Changes

- While the terminal title says that a dialog is open, tool events do not clear PERMISSION.
- A form or an address request of an MCP server puts the session in PERMISSION until it is answered.

## Capabilities

### New Capabilities

None.

### Modified Capabilities

- `session-panel`: two more cases in which the session waits for the user.

## Impact

- `claude-manager-events.el`, `claude-manager-state.el`, `claude-manager-hooks.el`, documentation. One existing test asked for the behavior that is corrected.
