# Design

## Context

See proposal.md (Why). Relevant current state:

- `claude-manager-naming-effective-name` already gives the order manual name > title > directory, and the panel uses it.
- The title is only updated on `Stop`/`StopFailure`: an idle timer reads the `ai-title` of the transcript (local) or does tail+grep over ssh (remote) and applies it with `claude-manager-core--apply-transcript`, which ignores the title if the session has a manual name.
- The buffer is named once in `claude-manager-host-eat--buffer-name` and is not renamed. No code looks up session buffers by name: everything goes through the handle (`claude-manager-host-buffer`). `eat-exec` uses the initial name as the process name, which nobody queries afterwards.
- The backends implement `cl-defgeneric`s of `claude-manager-host.el` (`start`, `buffer`, `live-p`, `kill`, `on-exit`, `exit-status`); there is a fake backend (`test/claude-manager-host-fake.el`) and a common contract (`test/claude-manager-host-contract.el`).
- Observed in Claude Code 2.1.347: the terminal title is `"<mark> <title>"`, with `✳` at rest and a spinning glyph (`◑`, `◐`…) while it works; the text is the same `ai-title` of the transcript, and it arrives the same way in ssh sessions. eat stores it (`eat-term-title`) and calls the terminal parameter `set-title-function`, which eat leaves as `ignore`.

## Goals / Non-Goals

**Goals:**
- That the title arrives through a notice from the backend, not through polling, and without I/O.
- That the spinner noise costs nothing: no registry writes, redraws or renames.
- A single point that decides the buffer name from the effective name.

**Non-Goals:**
- Generating or refreshing titles with a model (`claude -p`).
- Changing the registry format.
- Changing the terminal title the user sees inside the buffer.

## Decisions

### 1. New generic `claude-manager-host-on-title (handle fn)`

The backend calls `(funcall fn title)` with the raw title every time the terminal changes it. In eat it is installed with `(setf (eat-term-parameter eat-terminal 'set-title-function) …)` as soon as the terminal exists (inside `eat-exec-hook`, where the sentinel is already connected), and it calls the registered fns. A backend without titles never calls.

- Alternative: polling `eat-term-title` from a timer or from the panel redraw. Rejected: delay, periodic work even when nothing changes, and it would couple core to eat.
- Alternative: adding an argument to `host-start`. Rejected: `on-exit` already sets the pattern of registering callbacks on the handle.

### 2. Cleanup and filter in naming, application in core

`claude-manager-naming-clean-title` (pure): removes the leading mark (a non-alphanumeric character followed by a space), collapses spaces and newlines, and returns nil if it ends up empty. core applies the result through the same path as the transcript: if it is nil or equal to `session-title`, it does nothing; otherwise, it stores it, schedules the registry save and the redraw, and renames the buffer.

The handler only compares strings and, if it changed, updates the state; the save and the redraw are already deferred (`--schedule-save`, `events-schedule-redraw`). It meets the constraint of not blocking.

### 2b. Control and bidi characters out of the name

The title can come from a remote host and ends up in the buffer name. `clean-title` also removes the C0 and C1 control characters and DEL (whitespace is collapsed into a space, not removed) and the bidi control ones (U+202A–U+202E, U+2066–U+2069). `naming-buffer-name` applies the same cleanup to the manual name. Validation at the edge with a short positive list; the alternative of only collapsing spaces let through escape sequences and texts that look different from what they are.

### 2c. Between terminal and transcript the last one wins

Both sources write through the same path and the last title to arrive wins. In practice both bring the same text (the `ai-title`), so no per-run state is needed to give priority to the terminal; the alternative (ignoring the transcript after a terminal title) was rejected for that reason.

### 3. The title is stored even if there is a manual name

Today `--apply-transcript` discards the title if there is a manual name; so removing the manual name returns the directory name instead of the title (it contradicts the scenario "The user removes the manual name" when the title arrived after the rename). It is always stored: the effective name already gives priority to the manual one, so nothing visible changes while the manual one exists. It applies to both sources (terminal and transcript).

### 4. Buffer name: one function and one rename point

`claude-manager-naming-buffer-name (lugar name)` returns `*claude-manager:<lugar>*` if NAME is nil (name = directory), or `*claude-manager:<lugar>* <truncated NAME>`, with the truncation at `claude-manager-buffer-name-max-length` (defcustom, 60) and `…` at the end. `<lugar>` (the place) is still computed as today (host label or directory); it is stored in the handle or recomputed from the session.

`claude-manager-core--sync-buffer-name (session)`: computes the desired name, and if it differs from the current one of the live buffer, `(rename-buffer (generate-new-buffer-name deseado buf-actual))`. `generate-new-buffer-name` with the current buffer as IGNORE avoids the buffer clashing with itself and adds `<N>` if another buffer already has that name. It is called when applying a new title, in `claude-manager-rename`, and when starting/resuming the session (so that a resume starts already with the stored title).

- Alternative: renaming from the backend. Rejected: the name depends on the manual name, which belongs to core; `rename-buffer` works the same for any backend.
- Comparing with the desired name and not with a "remembered" name means that a manual `rename-buffer` by the user is overwritten at the next name change (scenario of the spec). Respecting it would require detecting manual renames; it is not worth it now.

### 5. Tests without real eat for the logic, with real eat for the wiring

- Unit: `clean-title` and `buffer-name` (marks, empties, newlines, truncation, no title).
- Fake backend: add a way to emit a title (`claude-manager-host-fake-emit-title`) and cover in core: panel name, registry written only once under the spinner, buffer rename, manual > title, remove manual, collision with `<N>`.
- Contract: `on-title` in `host-contract.el` for fake and eat.
- eat: the existing terminal test (`host-eat-test`) with a program that emits `ESC ] 0 ; ✳ title BEL` and checks that it reaches `on-title`.

## Risks / Trade-offs

- [The terminal title format is internal to Claude Code and may change (another mark, a "Claude" prefix, nothing)] → The cleanup only removes one mark character followed by a space; if it changes, the worst case is a name with one extra character or no title through the terminal, and the `ai-title` of the transcript remains as a fallback. Treat it as best effort, like `ai-title`.
- [The spinner emits titles several times per second] → String comparison before any effect; a test counts the registry writes.
- [Renaming a buffer while the user has it in `C-x b` or in ibuffer] → `rename-buffer` is immediate and safe with the live process; ibuffer updates on refresh.
- [Code or configuration of the user that depends on the fixed name `*claude-manager:<place>*`, e.g. `display-buffer-alist`] → The prefix `*claude-manager:<place>*` is kept at the start of the name, so a prefix regexp still works; note it in the README.
- [Before the first prompt Claude Code emits the generic title "Claude Code", which is taken as the title] → Accepted after the manual test: it corrects itself with the first prompt and on resume Claude Code emits the title of the conversation.
- [The title freezes after the first topic of the conversation] → Accepted (out of scope); the manual name (`r`) is still available.

## Migration Plan

No migration: the registry already stores `:title`. On update, the already open buffers are renamed at the next change of title or manual name; the new ones start with the full name. Rollback: revert the change; the buffers are named as before again at the next session.
