# Proposal

## Why

In a row's terminal, the `←` key opens the agent view, and a message written there launches a new agent with its own conversation. That agent inherits the row's hooks, so its events arrive as if they were the session's and change the saved conversation. If the session dies, `R` may open the agent's one. It was seen locally on 2026-12-23. It is the same problem as with `/fork`, solved in `ignore-background-copy-events`, by another route.

## What Changes

- The hook also sends nothing when it runs in an agent launched from the agent view. It recognizes it by two pieces of data in the `state.json` of its directory, and only if both match.
- The row's session keeps reporting after returning from the agent view, and so do `/background` copies.

## Capabilities

### New Capabilities

None.

### Modified Capabilities

- `session-panel`: the events of an agent launched from the agent view do not affect the row in whose terminal it was launched, whether local or remote.

## Impact

- `bin/claude-manager-hook`: the fork check is extended. The same script is used locally and remotely.
- `README.md`: the limitation about these agents is removed and what happens if one is opened in the row's terminal is explained.
- Remote sessions open at the time of updating keep the previous hook until Emacs is restarted and they are resumed.
