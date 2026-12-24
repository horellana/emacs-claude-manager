# Proposal

## Why

The README says that a fake event sent through the channel does not change the conversation that `R` resumes. It does: an event with another valid conversation UUID replaces the saved one. A security section must not promise what the code does not do.

## What Changes

- The accepted risk in "Event channel security" says that a fake event can also change the conversation that `R` resumes.
- The behavior does not change. The conversation of a session legitimately changes with `/clear`, `/branch` or `/background`, and the channel cannot tell those events from a fake one.

## Capabilities

### New Capabilities

None.

### Modified Capabilities

None. No behavior changes (`skip_specs`).

## Impact

- `README.md`, section "Event channel security".
