# Proposal

## Why

While Claude Code works, its animated indicator writes little but about 20 times per second. Each write makes eat process the terminal and Emacs draw the window again. In an isolated benchmark, a single visible session like that uses 40 % of one core, and a hidden one with 5000 lines of history, 24 %. Nobody needs to see that animation at 20 frames per second.

## What Changes

- When the user is not interacting with a session's terminal, its output is batched and shown about 5 times per second.
- On typing, pasting or clicking in it, the terminal shows each output at once again, until one second after the last input.
- The queries that Claude Code makes to the terminal are answered without waiting.
- New option `claude-manager-idle-output-interval` (0.2 s by default). With `nil` everything is always shown at once, as until now.
- When a session ends or its buffer is killed, no timer of its terminal stays alive. Today one of eat's stays for up to an hour.

## Capabilities

### New Capabilities

None.

### Modified Capabilities

- `session-terminal`: the requirement "No leftover drawing work" no longer requires each output to be shown on read when the terminal is idle. Requirements are added about the immediate response when interacting, queries, the integrity of the output and the end of the session.

## Impact

- `claude-manager-host-eat.el`: eat latencies according to activity, and timer cleanup.
- `test/claude-manager-host-eat-test.el`: the tests that require immediate drawing when idle change.
- `README.md`: the new option.
- While the user is not typing, Claude's text advances in 0.2 s jumps.
- The session title may arrive up to 0.2 s later. The state arrives through the hooks and does not change.
