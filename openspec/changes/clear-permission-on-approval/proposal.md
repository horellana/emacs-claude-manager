# Proposal

## Why

After the user approves a permission, the row stays in PERMISSION until the tool ends, which can take minutes, and the mode-line indicator repeats the false alarm in every buffer. The opposite also happens: the row leaves PERMISSION while a dialog is still waiting, if another subagent uses a tool or the main turn ends.

## What Changes

- The row leaves PERMISSION as soon as Claude Code resumes work, which it announces in the terminal title.
- The row stays in PERMISSION while the conversation or subagent that asked is still waiting, whatever the others do.

## Capabilities

### New Capabilities

None.

### Modified Capabilities

- `session-panel`: when a session enters and leaves PERMISSION.

## Impact

- `claude-manager-events.el`, `claude-manager-model.el`, `claude-manager-core.el`, `claude-manager-naming.el`, and possibly `claude-manager-state.el`.
