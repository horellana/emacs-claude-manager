# Proposal

## Why

To reach a session that needs attention, the user has to open the panel and choose its row. The mode-line indicator says that there is one, but only answers to the mouse.

## What Changes

- New command `claude-manager-next-waiting`, that visits the next session that needs the user, from any buffer. In the panel it is on `a` and in the menu.

## Capabilities

### New Capabilities

None.

### Modified Capabilities

- `session-panel`: a command to go through the sessions that need the user.

## Impact

- `claude-manager-commands.el`, `README.md`, `docs/usage.md` and the screenshot of the menu.
