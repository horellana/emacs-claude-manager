# Design

## Context

Every change that affects the panel ends in `claude-manager-events-schedule-redraw`, which runs `claude-manager-redraw-functions` from a timer, once per batch. `claude-manager-panel--rank` already decides that a session paused in CONFIRM counts as PERMISSION.

## Goals / Non-Goals

**Goals:** the same rule in the panel and in the indicator; no work on each redisplay.

**Non-Goals:** desktop notifications (they need D-Bus, which macOS lacks, and a synchronous call can block Emacs) and sounds. The indicator does not add a way to configure its text until someone needs it.

## Decisions

1. **Global minor mode, off by default.** It is the Emacs convention for anything that writes in the mode line (`display-time-mode`), and the user enables it with one line.
2. **Goes in `global-mode-string`**, as a symbol whose value is the string. Rejected: `mode-line-misc-info`, which many configurations and themes replace; they do keep `global-mode-string`.
   - The variable may be nil, a string or a list, and a list that starts with a symbol is a conditional: appending without care hides the text of another package or shows `*invalid*` (measured). Nil becomes `("" INDICATOR)`; a list that starts with a string or a list gets it appended; anything else is wrapped as `("" OLD INDICATOR)`. It is never added twice, and disabling removes only the indicator.
3. **The string is computed when the panel would be redrawn, not with `:eval`.** `:eval` would go through all the sessions on every redisplay of every window. `(force-mode-line-update t)`, for all windows, is called only if the text changes, because in PGTK each redisplay repaints the whole frame.
4. **Hangs from `claude-manager-redraw-functions`, not from `claude-manager-session-event-functions`.** The latter does not run on CONFIRM nor when a session is removed.
5. **Text `!N` for those waiting and `✓N` for the finished ones**, after the word `Claude`, with the faces of the panel states and the explanation in `help-echo`. The marks tell them apart without colors.
6. **The rule moves to `claude-manager-model.el`** as a function that returns `needs-permission`, `done` or another state for a session, taking CONFIRM into account, and the panel sorts with it. There are two real users.
7. **The string is marked as `risky-local-variable`.** Emacs drops the `keymap` and faces of a mode line string held by a variable that is not.

## Risks / Trade-offs

- [The indicator goes stale if a change does not schedule a redraw] → The panel would have the same bug; the tests cover removing a session and answering a CONFIRM.
- [Some configuration does not show `global-mode-string`] → It is documented that the indicator uses it.
