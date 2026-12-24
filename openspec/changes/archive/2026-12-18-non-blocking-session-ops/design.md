# Design

## Context

See proposal.md (Why). Current state on `dev` (5ef2076):

- Every synchronous ssh call goes through `claude-manager-remote--run`, which wraps `--run-async` with an `accept-process-output` loop. It has four callers: `--preflight` (10 s cap), `--verify-password` (10 s), `core--end-orphan` (15 s) and `core--stop-remote-background` (15 s).
- `core--await-remote-end` repeats the preflight with `sleep-for 1` during the grace period of the kill (12 s).
- `core--run-claude` runs `claude agents --json` and `claude stop` with `accept-process-output` (5 s cap). `--stop-local-background` polls with `sleep-for 0.5` for up to 10 s.
- `password-read` (`core--keychain-password`) and `y-or-n-p` (`core--confirm-stop`) are called in the middle of the chain, after the preflight.
- Worst case estimated by adding up the caps in the code, without measuring: ~60-70 s frozen when resuming remotely and ~20 s when resuming locally, not counting the time of the questions. Task 1 measures it for real.
- Already asynchronous and not touched: the remote reading of the title, the worktrees, the directory reading (`non-essential`) and the registry (small local I/O).

Dependency: `speed-up-ci-tests` is merged first and provides an injectable scheduler (`claude-manager-run-at-time-function` with the `claude-manager-run-at` wrapper and its cancellation), a fake timer queue that advances with `claude-manager-test-with-clock`, and the timings of `core` and `remote` as `defvar`. That change leaves `killed-at` with `float-time` and the two `sleep-for` loops as they are, so that this change rewrites them.

## Goals / Non-Goals

**Goals:**
- No session command waits for an external process or sleeps in the Emacs thread.
- Every wait has an explicit deadline and is cancellable, and when cancelled it leaves no live local processes.
- The tests of the operations run without real waits.

**Non-Goals:**
- Changing the time caps, the remote scripts or the registry format.
- Making the local I/O of the registry or of the local transcript asynchronous, unless the measurement of task 1 justifies it (more than 50 ms).
- Showing fine-grained progress (percentages): the operation in progress in the row is enough.

## Decisions

### D1. Callbacks plus an operation record per session

Each operation is a chain of steps with callbacks, like the current `--run-async`. Its state lives in an operation record per session: kind (`create`, `resume`, `kill`), visible step (INICIANDO, RETOMANDO, DETENIENDO, CONFIRMAR), live process and timer, pending continuation if it is paused, and the caller's CALLBACK. Each step checks that the operation is still the current one before acting, so a late callback from a cancelled operation does nothing.

Alternatives rejected:
- **Emacs threads:** they are cooperative, a `user-error` in a thread does not reach the user, and `read-passwd` outside the main thread is fragile.
- **A promise library or `aio`:** adds a dependency for four short chains.
- **A general abstraction of chainable tasks:** there is no second implementation that justifies it; the operation record covers what is needed.

### D2. The operation is transient and is not a state

The visible step is stored outside `claude-manager-session-state`, in a table of operations by session id, and is never written to the registry. The state machine (`claude-manager-state.el`) does not change. The panel shows the step of the operation instead of the state when there is one. If Emacs is closed midway, the session is still MUERTA (dead) in the registry and can be resumed.

When creating, the session is registered in memory instantly with its operation so that the panel shows it, but it is saved to the registry only when Claude Code is launched. If the creation fails, it is removed from memory. The existing scenario "Wrong password: no new row appears" of `remote-sessions` is interpreted as "no new row remains": the provisional row exists while the operation lasts and disappears with the error.

### D3. Decisions midway pause the operation

When the preflight or `claude agents` reveal a background session, an orphan or a locked keychain with no remembered password, the operation saves its continuation, moves to CONFIRMAR and gives notice with `message` (what is being asked and "pulsa R para responder, k para cancelar" (press R to answer, k to cancel)). `R` on that row asks the question (`y-or-n-p` or `password-read`) from the command, that is, by an action of the user, and resumes the continuation. `k` cancels with the same rejection message as today (D11). A pause expires after `claude-manager-core--confirm-timeout` seconds and is then cancelled.

With `claude-manager-resume-stop-running` set to `t` or `nil` there is no pause: it decides without asking, as today. If there is a background session and an orphan at the same time, there are two successive pauses, in the same order as today (the background one first).

On confirmation the preflight is not repeated: the stop script and the `end-orphan` one check the state on their own.

Alternatives rejected:
- **Asking in the minibuffer when the result arrives:** takes the focus away while the user is typing in another buffer.
- **Mixing according to latency:** two UI paths for the same thing and more test cases.

### D4. One operation per session and cancellation with `k`

Before starting, an operation checks the table. If there is already one for that session, the new request is rejected with `message`. The exception is `R` on a row in CONFIRMAR, which answers the pause. `k` on a row with an operation cancels it: it cancels its timer, kills the process group of the ssh or `claude` in progress with `claude-manager-remote--kill-group` and calls the CALLBACK with `cancelled`. `C-g` stops being of use because there is no longer any wait in the Emacs thread.

### D5. Public API

```elisp
(claude-manager-create DIR &optional CALLBACK)  ; => the provisional session
(claude-manager-resume ID &optional CALLBACK)   ; => the session
(claude-manager-kill   ID &optional CALLBACK)
;; CALLBACK: (lambda (status session err))
;; status: ok | error | cancelled | declined; err: text of the error or nil
```

The functions return instantly. Errors detectable before starting (unknown session, not MUERTA, no conversation, nonexistent local directory, invalid remote path, operation already in progress) are still a synchronous `user-error`. This keeps the tests that expect them.

`claude-manager-kill` on a live session without an operation is still immediate (killing the terminal does not wait) and calls the CALLBACK instantly. Its new role is cancelling an operation in progress.

This breaks the API: whoever used the return value as an already launched session must pass a CALLBACK. The only consumers are the package's tests.

### D6. Late errors

An error that today is a `user-error` midway becomes an `(error TEXT)` of the operation. It is shown with `(message "%s" TEXT)`, goes to the CALLBACK and is kept in the row's tooltip until the next operation on it. The texts do not change: they are a contract of tests and docs.

### D7. Waits with timers instead of `sleep-for`

- `await-remote-end`: a timer re-arms the asynchronous preflight every 1 s while the orphan remains and the grace period has not run out. In the same change, `killed-at` moves from `float-time` to `claude-manager-now`, so that the grace period and the deadline use the injected clock.
- `--stop-local-background`: asynchronous `claude stop` and then asynchronous `claude agents` re-armed with a timer every `--background-poll` s up to `--background-stop-wait`. An in-flight `claude agents` never overlaps with the next one.
- All timers go through `claude-manager-run-at` (single shot; REPEAT is not needed).
- To know whether a timer is still scheduled, `claude-manager-timer-pending-p` (from `speed-up-ci-tests`) is used, never `timer-list`: a fake timer is not in `timer-list`.

### D8. Tests without real waits

A helper `claude-manager-test-await (FORM)` runs the operation with a CALLBACK that stores the result and advances the fake timer queue until it arrives, with a cap on steps. It is built on the helpers of `speed-up-ci-tests`: `claude-manager-test-advance-clock` to move the clock and fire the expired timers in order, and `claude-manager-test-settle` for the round of already expired timers. It does not define its own way of advancing the queue. The ~182 calls to `claude-manager-create` and `claude-manager-resume` change only in the call, not in their assertions. For real processes (stubs of ssh and `claude`), the helper pumps `accept-process-output` with a short cap, like the tests of `--run-async`.

`claude-manager-remote-core-test-with` runs today on real timers, because the synchronous `remote--run` would wait forever for a fake timeout. That exception is removed in slice 4, along with `remote--run`.

An "Emacs keeps responding" test resumes a session whose stub takes 1 s and checks that the call returns in less than 50 ms and that the operation ends afterwards, through the CALLBACK. Checking that a real timer fires during the operation does not work: Emacs runs timers inside `accept-process-output` and `sleep-for` (verified on Emacs 31.1), so that test would also pass with the synchronous code, which does not read the keyboard while it waits. What blocks the user is the time the command takes to return control to the command loop, and that is what is measured.

### D9. Specs

"Emacs does not block" of `session-panel` now covers the user's actions. "Emacs does not block with remote sessions" of `remote-sessions` covers creating, resuming, killing and the keychain. The new requirements are ADDED, so as not to clash with the MODIFIED ones of `resume-background-session`. The questions of that change ("se pregunta al usuario…" (the user is asked…)) are still valid: they are now asked when answering the pause.

### D10. Order of work

A single change in 4 sequential slices, because they share `core.el` and the API contract:

1. **Core:** operation table, indicator in the panel and order by attention, pause and expiry, `R` and `k`, asynchronous `--preflight` and the test helper.
2. **Remote:** create and resume with keychain, background session and orphan asynchronous, `await-remote-end` with timers and `killed-at` with the injected clock.
3. **Local:** resume with asynchronous `claude agents` and `claude stop`.
4. **Cleanup:** `claude-manager-remote--run` and `core--run-claude` are removed, and the calls in the tests are migrated.

Before slice 1, how much each operation blocks today is measured (task 1), to have a baseline and validate afterwards.

### D11. Details fixed with the test plan

Answers to the open questions of the test plan, approved by the user on 2026-12-16:

1. **Internal names.**
   - The visible step is read with `claude-manager-operation-step` (ID) and written with `claude-manager-operation-set-step` (ID STEP), in `claude-manager-model.el`. The steps are `starting`, `resuming`, `stopping` and `confirm`, or nil.
   - `claude-manager-remote--preflight` and `claude-manager-remote--verify-password` become asynchronous with a CALLBACK as the last argument: `(PLIST ERR)` and `(OK)`.
   - An invalid id or a host with an invalid name are still a synchronous `user-error`.
2. **`k` on a row with an operation does not ask for confirmation.** Cancelling loses nothing. The confirmation of "Kill and forget sessions" still applies to live sessions.
3. **Endings that are not success:**

   | Ending | CALLBACK status | Message |
   |---|---|---|
   | `R` and the answer is no | `declined` | today's rejection text |
   | option `nil` | `declined` | today's rejection text |
   | `k` on CONFIRMAR | `declined` | today's rejection text |
   | `k` in the middle of a step | `cancelled` | "Operación cancelada" (Operation cancelled) |
   | expiry | `cancelled` | "La confirmación caducó; no se retomó la sesión" (The confirmation expired; the session was not resumed) |

   The own CALLBACK of `claude-manager-kill` when it cancels an operation receives `ok`.
4. **The question about a pause.** `R` cancels the expiry timer before asking. A `C-g` at the question leaves the operation paused, with a new expiry, so that it can be answered again.
5. **Immediate local failures are still synchronous.** `jq`, `emacsclient` or `timeout` are missing, or the backend does not start ("Cannot start claude"). A local `claude-manager-create` waits for nothing and calls the CALLBACK before returning.
6. **DETENIENDO** is the step of a resume while the background session is being stopped or the orphan is being killed, after confirming. `claude-manager-kill` on a live session is still immediate.
7. **`x`, `r` and `t` on a row with an operation are rejected** with the operation-in-progress message, because forgetting or saving a provisional row would break D2. `RET` behaves as today.
8. **New texts, exact:**
   - Rejection: "Ya hay una operación en curso en esta sesión" (There is already an operation in progress in this session).
   - Pause: "«NOMBRE»: PREGUNTA Pulsa R en el panel para responder o k para cancelar." ("NAME": QUESTION Press R in the panel to answer or k to cancel.). NOMBRE is the effective name of the session and PREGUNTA the text of the question that will be asked.
   - Cancellation and expiry: those in the table of point 3.
   - `k` on the keychain pause: `declined` with "No se desbloqueó el llavero de HOST" (The keychain of HOST was not unlocked) (HOST is the remote host). That pause had no previous rejection text; approved by the user on 2026-12-18.

The test stubs gain a delay option (`test/bin/ssh-stub` and `claude-agents-stub`), and each existing test is migrated in the slice whose change breaks it: each slice leaves the suite green.

## Risks / Trade-offs

- [A late callback acts on an operation already cancelled or replaced] → Each step checks that its operation is still the current one (D1). There are cancellation tests in the middle of each step.
- [The pause goes unnoticed and the session is left unresumed] → The `message` when pausing, the row at the top of the panel and the expiry, which returns it to MUERTA.
- [Migrating ~182 calls in the tests introduces errors] → The `claude-manager-test-await` helper limits the change to the call. Slice 4 does it with a script and reviews the diff.
- [The provisional row when creating contradicts the letter of "no new row appears"] → The interpretation is documented (D2) and there is a test that the row disappears with the error.
- [Killing the local ssh does not end the remote process instantly] → It already happens today. The remote watchdog ends it in seconds and `await-remote-end` waits for it when resuming.

## Migration Plan

No data migration: the registry does not change. Rollback is reverting the merge. An interrupted operation leaves nothing persisted (D2).

## Open Questions

- Default value of `claude-manager-core--confirm-timeout`: resolved, 300 s (5 minutes), confirmed by the user on 2026-12-18 after the manual test.
