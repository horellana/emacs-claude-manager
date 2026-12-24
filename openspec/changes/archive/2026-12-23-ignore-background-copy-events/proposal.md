# Proposal

## Why

`/fork` creates a copy of the conversation that runs in the background and inherits the `--settings` hooks, with the identifier of the same panel row. Its events arrive as if they were the session's: they change the row's `claude-session-id` and title, and may change its state, even though the user is still in the original conversation. If that session dies, `R` opens the fork and not the original. It was seen on `mac` on 2026-12-23 with Claude Code 2.1.357.

## What Changes

- The hook sends nothing when it runs in a fork. It recognizes it by the directory of the background session (`CLAUDE_JOB_DIR`), whose `state.json` names the conversation it was forked from.
- The other background sessions keep reporting to the row. This is needed because the `←` key (agent view) moves the session itself to the background, and on returning one keeps working in it in the same terminal.
- Sessions launched from Emacs start without that variable, so that an Emacs opened from a fork is not left without events.
- Conversation changes in the foreground (`/clear`, `/resume`, `/branch`) keep updating the row as until now.

## Capabilities

### New Capabilities

None.

### Modified Capabilities

- `session-panel`: the events of a fork do not affect the row of the session it came from, whether local or remote.

## Impact

- `bin/claude-manager-hook`: a check at the start. The same script is used locally and remotely.
- `claude-manager-host-eat.el`: the environment of the terminal process.
- `README.md`: what is seen in the panel after `/fork`.
- Remote sessions open at the time of updating keep the hook they were launched with until they are resumed from a restarted Emacs.
