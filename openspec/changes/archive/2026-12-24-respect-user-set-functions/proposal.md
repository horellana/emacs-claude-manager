# Proposal

## Why

`claude-manager-panel-name-function` is a public option, but starting the package overwrites it, so a function set in the user's configuration is never used. `claude-manager-default-backend-function`, which the documentation invites to configure, is overwritten when the default terminal is loaded.

## What Changes

- The package no longer writes over either of them. The default of the name option is the function that was being forced.

## Capabilities

### New Capabilities

None.

### Modified Capabilities

- `session-panel`: functions chosen by the user are kept.

## Impact

- `claude-manager-panel.el`, `claude-manager-core.el`, `claude-manager-host-eat.el`. Without configuration nothing changes.
