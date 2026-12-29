# Design

## Context

See proposal.md for the motivation. `claude-manager-host-start` creates a buffer on every start, and creating and resuming share `claude-manager-core--start`. A handle remembers its buffer after its process ends, but `claude-manager-host-buffer` returns only live terminals. Only `claude-manager-host-eat.el` may name symbols of eat.

A spike with eat 0.9.4 in a terminal Emacs, restarting in the same buffer, showed:

- `eat-mode` followed by `eat-exec` works again in a used buffer: keys, local variables, windows and process size are right, also when restarting from the exit of the old process.
- `kill-buffer-hook` survives `eat-mode`, so each restart adds one more function.
- `claude-manager-host-kill` on the old handle kills the new process, because both handles share the buffer.
- A window that showed the buffer before it was hidden goes back to line 1 when it shows it again; with a new buffer this does not happen.
- `claude --resume` draws the conversation again, so keeping the old content repeats it on every resume. In full-screen mode the buffer held little more than the last screen.

Not tried: a real SSH drop, a graphical Emacs, a compacted conversation.

## Goals / Non-Goals

**Goals:** one buffer per session with no new state to keep in sync; nothing of an earlier run can reach the current one.

**Non-Goals:** keys or hints in the dead buffer; keeping the output of earlier runs.

## Decisions

1. **Erase the previous content.** Rejected: keeping it above the new terminal, which repeats the conversation on every resume. The user accepted losing the last error message of ssh; the row already tells a lost connection apart.
2. **Two optional generics in the interface.**
   - `claude-manager-host-last-buffer HANDLE` returns the terminal buffer of HANDLE, live or dead, or nil if it is gone or, once dead, was put to another use (decision 3). By default, what `claude-manager-host-buffer` returns, whose meaning does not change.
   - `claude-manager-host-restart BACKEND PREVIOUS ID DIR ARGS` starts like `claude-manager-host-start`, in the buffer of the handle PREVIOUS if it can. By default it calls `claude-manager-host-start`.
   - Rejected: an optional argument in `claude-manager-host-start`, which every backend would have to accept.
3. **`core` restarts whenever the session has a handle.** After an Emacs restart there is none, and it starts normally. The eat backend decides whether the buffer is reusable: alive, still in `eat-mode` and without a live process. Otherwise it creates one, as today, so a buffer the user put to another use is left alone. A renamed buffer is reused, and the existing name sync names it again.
4. **Erase inside the restart, right before starting the process.** The preflight, the questions and the `nc` check have all ended by then, so failing or cancelling any of them leaves the buffer intact. The buffer is widened first. The undo history is dropped too, so that undoing cannot bring the previous run back.
5. **The old handle lets go of the buffer only when the start succeeds.** Its timers are cancelled, its function is removed from `kill-buffer-hook` and its buffer slot is cleared, so it can no longer act on the buffer. If the start signals an error, the buffer is kept in the state of a dead terminal, without its previous content, and the old handle keeps it, so the next resume reuses it. A start in a new buffer that fails still kills that buffer.
6. **Correct old window positions on first display.** Erasing the buffer collapses every remembered position to its beginning: those in `window-prev-buffers` and also those in saved window configurations, such as another tab of `tab-bar-mode`. So the buffer notes which windows have shown the current run, starting with those that show it at the restart. When another window shows it for the first time with its point at the beginning of the buffer, `claude-manager-host-eat--on-window-change` moves the point to the cursor of the terminal, or to the end if the process has already died. Any other position, and any later one, is respected. This applies only after a restart.
   - Rejected: noting at the restart the windows that have the buffer in `window-prev-buffers`, which misses saved window configurations.
   - Rejected after trying them: `switch-to-buffer-preserve-window-point` set to nil in the buffer does not cover `previous-buffer`; dropping the entries from `window-prev-buffers` makes `previous-buffer` skip the session.
7. **Forgetting calls `claude-manager-host-kill` on the handle.** It is idempotent and already kills the buffer of a dead process. It now kills only the buffer that `claude-manager-host-last-buffer` returns, so one put to another use survives.
8. **Opening a row uses `claude-manager-host-last-buffer`.** The other callers, which look for a live terminal, keep `claude-manager-host-buffer`.

## Risks / Trade-offs

- [Text the user typed in the dead buffer, which is editable, is lost on resume] → Accepted: it is a terminal, and its content is erased by design.
- [Starting `claude` or `ssh` may fail after the erase, by exiting at once] → The buffer shows the new error and stays reusable; the conversation is not in the buffer but in Claude Code.
- [Decision 6 was not tried in the spike] → A test in a real terminal Emacs covers `switch-to-buffer` and `previous-buffer` before the rest is built on it.
- [`C-g` in the instant between creating the process and finishing the start leaves that process unmanaged] → Not addressed: it already happened with a plain start, most launches run where Emacs does not accept `C-g`, and handling it also involves the operations of `core`.
- [Two window positions are not corrected or are corrected too much: restoring a saved configuration of a window that still showed the buffer at the restart goes to the beginning, and splitting a window placed at the beginning shows the cursor in the new half] → Accepted: both are rare, nothing is lost and moving the point fixes them.
