# Proposal

## Why

The check that the local `nc` supports Unix sockets (`nc -h`) is the only synchronous wait of the package. It runs once per `nc` binary, but an `nc` that does not answer freezes Emacs for up to 5 s.

## What Changes

- The check runs in the background, as a step of creating or resuming a local session. While it lasts, the row shows STARTING or RESUMING and `k` cancels it.
- A result already known is used at once: nothing is launched and an unusable `nc` is refused instantly, as today.
- An `nc` found unusable by a running check is reported in the echo area with the same text as today; the provisional row disappears, or the session stays DEAD.
- An `nc` whose help only lists `-u` (UDP) is no longer taken as one with Unix sockets.
- No synchronous wait is left in the package.

## Capabilities

### New Capabilities

None.

### Modified Capabilities

- `session-panel`: checking the dependencies does not block Emacs.

## Impact

- `claude-manager-hooks.el`: resolving the programs no longer runs any of them.
- `claude-manager-core.el`: creating and resuming a local session.
- `timeout` is still a dependency: the hook script uses it.
