# Proposal

## Why

`Ctx` is five times too high for every current model. The package assumes a window of 200,000 tokens unless the model name carries `[1m]`, but the current models have a window of 1,000,000 and Claude Code names them without that mark. The cell also sticks at 100% from 200,000 tokens on. Since 2.1.345 Claude Code sends the real window in its hook events, and the package drops it.

## What Changes

- The hook script forwards the window size of the event, and the panel computes `Ctx` with it.
- When no event brought the size, the configured table applies, now with 1,000,000 as the default and the older models listed with 200,000. **The default value of two options changes.**

## Capabilities

### New Capabilities

None.

### Modified Capabilities

- `session-panel`: the window comes from Claude Code when it sends it.
- `event-channel`: an event may carry one numeric field.

## Impact

- `bin/claude-manager-hook`, `claude-manager-events.el`, `claude-manager-model.el`, `claude-manager-core.el`, `claude-manager-naming.el`, `docs/usage.md`.
- Sessions launched before the upgrade keep working; if their hook script does not send the size, the table applies.
