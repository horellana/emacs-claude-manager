# Proposal

## Why

When a turn ends with work in the background, the row says DONE and the mode-line indicator counts it, although Claude Code goes on by itself when that work ends. Claude Code says in `Stop` what is still running, and the package drops it.

## What Changes

- A turn that ends with a subagent still running leaves the session in WORKING.
- A turn that ends with a command still running is shown as DONE or IDLE with the number of commands: `DONE +1`.
- A session left in WORKING by mistake moves to DONE when Claude Code reports that it has been idle.

## Capabilities

### New Capabilities

None.

### Modified Capabilities

- `session-panel`: what the end of a turn means when there is work in the background.

## Impact

- `bin/claude-manager-hook`, `claude-manager-events.el`, `claude-manager-state.el`, `claude-manager-model.el`, `claude-manager-panel.el`, documentation.
