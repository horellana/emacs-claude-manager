# Proposal

## Why

Creating, resuming and killing sessions freezes Emacs while it waits for ssh or `claude`: up to ~60-70 s when resuming a remote session (preflight, waiting for the grace period, keychain verification, stopping the background session and the orphan) and ~20 s when resuming a local one (`claude agents`, `claude stop` and its wait). Meanwhile the user cannot edit, and `C-g` is the only way out. The package already requires not blocking when receiving events; the user's actions still block.

## What Changes

- Creating, resuming and killing sessions become **asynchronous operations**: the command returns instantly and the work (ssh, `claude agents`, `claude stop`, waits) continues with processes and timers.
- The row shows the operation in progress (INICIANDO (starting), RETOMANDO (resuming), DETENIENDO (stopping)) without changing the state of the session. When creating, a provisional row appears that is not saved in the registry until Claude Code is launched.
- When the operation needs a decision from the user midway (stopping a background session, killing an orphan process, the keychain password), **it pauses** in CONFIRMAR (confirm): the row moves up with NECESITA-PERMISO and the user answers with `R` on the row, which opens the question in the minibuffer, or cancels with `k`. No question appears on its own from a callback. The pause expires.
- One operation per session: a second request on the same session is rejected with a message. `k` on a row with an operation in progress cancels it and kills its processes.
- Errors that today are a `user-error` midway through the operation (host not responding, keychain, "no se pudo detener…" (could not stop…)) are reported with the **same text** in the echo area and in the row. Prior validation errors (unknown session, not dead, nonexistent directory) are still an immediate `user-error`.
- **BREAKING (Lisp API)**: `claude-manager-create`, `claude-manager-resume` and `claude-manager-kill` return instantly and accept an optional CALLBACK that receives the result. They no longer return the session ready, nor signal late errors.
- The internal synchronous calls are removed: `claude-manager-remote--run`, `claude-manager-core--run-claude` and the loops with `sleep-for`.
- Depends on `speed-up-ci-tests` (injectable timer scheduler and timings in `defvar`), which is merged first.

## Capabilities

### New Capabilities

None.

### Modified Capabilities

- `session-panel`: "Emacs does not block" is extended to the user's actions. The operation visible in the row, the paused confirmation, one operation per session with cancellation and the reporting of late errors are added. "Order by attention" sorts rows in CONFIRMAR with NECESITA-PERMISO.
- `remote-sessions`: "Emacs does not block with remote sessions" now also covers creating, resuming, killing and unlocking the keychain.

## Impact

- Code: `claude-manager-core.el` (create, resume, kill, keychain, stops), `claude-manager-remote.el` (asynchronous preflight and password verification, `--run` is removed), `claude-manager-commands.el` (`R` and `k` on rows with an operation), `claude-manager-panel.el` (operation indicator and order), `claude-manager-model.el` (transient operation per session).
- Tests: the ~182 calls to `claude-manager-create` and `claude-manager-resume` in 5 test files now wait for the CALLBACK with the fake timer queue. The deadline tests for `--stop-local-background` and `--await-remote-end` are rewritten.
- Docs: README (behavior of `R`, `k` and transient states).
- No new dependencies. No changes to the registry format.
