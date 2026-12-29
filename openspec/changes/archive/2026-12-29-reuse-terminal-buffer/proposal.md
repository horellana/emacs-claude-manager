# Proposal

## Why

Resuming a session always creates a new terminal buffer and leaves the dead one behind. With remote sessions that lose their connection often, the buffer list fills with dead terminals that differ from the live one only by a `<2>` suffix.

## What Changes

- Resuming a session reuses its dead terminal buffer, in the windows that already show it. A session has at most one terminal buffer.
- The previous content is erased just before the new process starts, never while the resume is still being checked or waits for an answer.
- A resume that fails to start does not destroy the buffer.
- Opening a DEAD row shows its terminal buffer if it still exists.
- Forgetting a session also kills its dead terminal buffer, unless the user put it to another use.

Killing a session does not change: it still closes its buffer. Out of scope: resuming from the terminal buffer itself (a later change), reconnecting without a user action, and cleaning up dead buffers left by earlier versions.

## Capabilities

### New Capabilities

None.

### Modified Capabilities

- `session-terminal`: one terminal buffer per session, and the history it keeps starts at the last start of Claude Code.
- `session-panel`: opening a DEAD row, and forgetting a session.

## Impact

- `claude-manager-host.el`: two new optional operations of the backend interface.
- `claude-manager-host-eat.el`: starting in an existing buffer.
- `claude-manager-core.el`: launching a resumed session, forgetting.
- `claude-manager-commands.el`: opening a row.
