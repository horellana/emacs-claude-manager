## Why

When the keychain of a remote Mac is locked, the launch script asks Emacs for the login password through the event channel: it sends a nonce and Emacs answers with the password as JSON. So the channel, which is reachable by every process of the user on both machines, carries a secret, and the password goes through a shell variable, `nc`, `jq` and a pipe. All of that exists only because macOS `security` reads from the terminal under `ssh -tt`, which was taken for an obstacle. It is the simpler way in: Emacs owns that terminal and can type the password when `security` asks for it.

## What Changes

- The launch script runs `security unlock-keychain` on the terminal, with echo off, and Emacs types the password once, when the prompt appears.
- If the prompt does not appear in time, Emacs forgets the password and types nothing.
- The launch ends with the existing `keychain-unlock-failed` error when `security` fails, so `claude` never starts while a password is waiting to be typed.
- **BREAKING** (internal protocol): the `password` operation, its nonce and the password table are removed. The channel only carries events and never answers.
- The backend contract gains one optional operation, "type this text once when this prompt appears". A backend without it leaves the prompt for the user to answer.
- The tests model the terminal prompt of `security`, and the optional test against a real Mac runs the whole launch against a throwaway keychain, never the user's.

Out of scope: the check of the password before the launch (it keeps using stdin without a terminal), and hosts where Claude Code takes its credentials from a file while the keychain is locked.

## Capabilities

### New Capabilities

None.

### Modified Capabilities

- `remote-sessions`: how the password reaches the host, and what happens when nobody asks for it.
- `event-channel`: the `password` operation is removed; the channel never answers.

## Impact

- Code: `claude-manager-core.el` (launch script and launch), `claude-manager-host.el`, `claude-manager-host-eat.el`, `claude-manager-channel.el`, `claude-manager-events.el`, `claude-manager-remote.el`.
- Tests: the fake `ssh` and `security`, the remote pipeline, channel, events, remote and timeouts tests, and the optional test with a real host.
- Docs: `docs/how-it-works.md`, `docs/remote-sessions.md`, `docs/development.md`, `docs/upgrading.md`.
- Users: no option changes. The line `password to unlock default: ` can be seen at the top of the terminal of such a session.
