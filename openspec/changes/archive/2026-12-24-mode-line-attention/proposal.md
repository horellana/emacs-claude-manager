# Proposal

## Why

To know that a session is waiting, the user has to look at the panel. While they edit in another buffer, a permission request can go unnoticed for minutes, which is exactly what the package is meant to avoid.

## What Changes

- New global minor mode `claude-manager-mode-line-mode`, off by default, that shows in the mode line how many sessions are waiting for an answer and how many finished without having been looked at.
- It shows nothing when there are none. Clicking on it opens the panel.

## Capabilities

### New Capabilities

None.

### Modified Capabilities

- `session-panel`: the sessions that need attention are also announced outside the panel.

## Impact

- New file `claude-manager-mode-line.el`, loaded from `claude-manager.el`.
- `claude-manager-panel.el` and `claude-manager-model.el`: the rule that says what a row waits for is shared.
- Documentation of the option.
