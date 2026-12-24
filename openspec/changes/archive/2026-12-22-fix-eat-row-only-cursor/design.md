# Design

## Context

`eat-exec` creates the process with the filter `eat--filter`, which queues the output and passes it to eat's parser. The parser stores the CSI parameters in reverse order, and for `H` and `f` it calls `(eat--t-goto (caadr params) (caar params))` (eat 0.9.4, `eat.el:3543`). With a single parameter, the row is left as `nil` and the number is passed as the column.

`claude-manager-host-start` already hooks into the process in `eat-exec-hook`, before Emacs reads its first output.

## Goals / Non-Goals

**Goals:**
- That what Claude Code draws stays in its row, in local and remote sessions, with whatever eat the user has installed.

**Non-Goals:**
- Fixing eat for the rest of Emacs. It is worth reporting it to eat, but this change does not depend on that.
- Other sequences that eat reads wrong. `CSI n r` is read with the same pattern, but it does not appear with a single parameter in the captured output of Claude Code.
- Finding out why the `claude` on the Mac uses the short form and the local one does not.

## Decisions

1. **Rewrite the output before eat reads it.** In each session's process, the output goes through a function that changes `ESC[nH` to `ESC[n;1H` and `ESC[nf` to `ESC[n;1f`. They are equivalent according to the standard, so if eat fixes the bug the rewrite remains harmless. Rejected alternatives:
   - An advice on `eat--t-goto`: it affects all terminals, and at that point `ESC[5H` can no longer be told apart from `ESC[;5H`, which is correct.
   - Redefining eat's parser: it copies a long internal function that changes between versions.
   - Patching the package in Guix: it does not fix things for someone who installs eat another way.

2. **Split sequences are held back.** Emacs can deliver `ESC[5` in one read and `0H` in the next. If a chunk ends in a possible prefix of the sequence (`ESC`, `ESC[` or `ESC[` with digits), that ending is kept and prepended to the next chunk. It delays nothing visible, because an incomplete sequence draws nothing. What is held back belongs to each session: two sessions do not share state.

3. **The rest of the output passes through intact.** Only sequences with exactly one numeric parameter are touched. `ESC[H`, `ESC[n;mH`, `ESC[;mH`, the private ones (`ESC[?...`) and those that end in another letter do not change.

4. **The work per read is one search over the received chunk**, with no timers or waits: the filter does not block Emacs.

## Risks / Trade-offs

- [The process ends with a prefix held back] → only an incomplete sequence is lost, which drew nothing.
- [It composes with `eat--filter`, an internal detail of eat] → it is added with `add-function` on the process filter, without naming `eat--filter`, as is already done with the sentinel.

## Migration Plan

There is no data or options to migrate. Live sessions stay as they are until they are relaunched or resumed. To revert, reverting the commit is enough.
