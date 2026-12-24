# Proposal

## Why

With active Claude Code sessions, Emacs uses a lot of CPU even though only the spinner changes on screen. In PGTK Emacs every redisplay repaints the whole window, and each session's terminal causes three redisplays for every Claude Code output: one is necessary and the other two show nothing new. Sessions whose buffer is not visible cost almost the same.

In an isolated reproduction (Emacs 31.1 PGTK with `-Q`, 3490×1931 window, 4 updates per second, 6 s per case, three cases in parallel), removing the two extra redisplays lowered CPU from 72 % to 31 % with the session visible, and from 59 % to 23 % with the session hidden.

## What Changes

- Each Claude Code output is drawn when it is read, without a second redisplay later.
- A session's terminal stops scheduling, after each output, the correction of shell prompt annotations, which sessions already have disabled.
- It affects only claude-manager session buffers. The user's other eat terminals do not change.

Out of scope: the cost of repainting the whole window in PGTK and the cost of each scroll step, which this change does not reduce.

## Capabilities

### New Capabilities

### Modified Capabilities
- `session-terminal`: new requirement "No leftover drawing work".

## Impact

- Code: `claude-manager-host-eat.el`.
- Tests: `test/claude-manager-host-eat-test.el`.
- Docs: none; there are no new options or keys.
- The `fix-eat-row-only-cursor` change, already merged into `dev`, touches the same files; this change is built on top of it.
