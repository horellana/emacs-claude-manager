# Tasks

Prerequisite: `speed-up-ci-tests` merged into `dev` (injectable scheduler, fake timer queue and timings in `defvar`). The implementation branch starts from that `dev`.

## 1. Baseline

- [x] 1.1 Measure how much each operation blocks today and save it in `openspec/changes/non-blocking-session-ops/baseline.md`. Operations: create remote, resume remote (with nothing alive, with a background session, with an orphan and within the grace period), verify password, resume local (with and without a background session) and read a 2 MiB local transcript. Load: the tests' ssh and `claude` stubs with delays of 0, 2 and 5 s. Method: the time the call to the command takes to return (what the user waits without being able to type; a real timer does not work because it runs during `accept-process-output` and `sleep-for`), 5 repetitions, median and worst case, with the machine and the Emacs version. Verified with the table in `baseline.md`.

## 2. Operations core (slice 1)

- [x] 2.1 Add the table of operations per session (kind, visible step, process, timer, continuation, CALLBACK, error) and the "current operation" check of each step (D1, D2). Pending-timer checks use `claude-manager-timer-pending-p`, never `timer-list`. Verified with unit tests: a new operation on a session with an operation is rejected with a message, and a callback from a cancelled operation does nothing.
- [x] 2.2 Show in the panel the step of the operation instead of the state, with the error in the tooltip, and sort CONFIRMAR together with NECESITA-PERMISO. Verified with panel tests for each step and for the order (scenario "An operation waits for confirmation").
- [x] 2.3 Add the helper `claude-manager-test-await` on top of `claude-manager-test-advance-clock` and `claude-manager-test-settle`, with a cap on steps (D8). Verified with a test of the helper: an operation of 10 s of fake timers ends in less than 0.1 real s, and one that never calls the CALLBACK fails on the cap and does not hang.
- [x] 2.4 Implement the CONFIRMAR pause: save the continuation, give notice with `message`, `claude-manager-core--confirm-timeout` and the expiry (D3). Verified with tests of the scenarios "The pause expires" and "The option decides without asking", and that the minibuffer does not open on pausing.
- [x] 2.5 `R` on a row in CONFIRMAR asks the question and resumes; `k` on a row with an operation cancels it and kills its processes (D4). Verified with tests of the scenarios "The user confirms", "The user declines" (same text as today), "Resume twice" and "Cancel an operation in progress", and that after cancelling no live `claude-manager-*` process remains.
- [x] 2.6 Make `claude-manager-remote--preflight` asynchronous on top of `--run-async`, with the same errors by callback (D6). Verified with the preflight tests migrated to the asynchronous form and with the scenario "The host does not respond when resuming".
- [x] 2.7 Document in the README the visible steps, the CONFIRMAR pause and the use of `R` and `k` on rows with an operation. Verified by reviewing the diff.

## 3. Remote operations (slice 2)

- [x] 3.1 Create remotely in an asynchronous way, with the provisional row in INICIANDO that is only saved on launch and disappears on an error (D2). Verified with tests of "Successful creation", "The creation fails", "Slow host when creating" and "Wrong password" (no row remains).
- [x] 3.2 Make the keychain verification asynchronous and ask for the password when answering the pause. Verified with tests of "Keychain locked when resuming" and "Remembered password", and that the password does not appear in the argv of any process.
- [x] 3.3 Make `--stop-remote-background` and `--end-orphan` asynchronous, each after its pause, in the current order (the background one first). Verified with the tests of `resume-background-session` and of the orphan migrated, including "It does not stop in time" and "The remote process does not end", without real waits.
- [x] 3.4 Rewrite `--await-remote-end` with timers on the scheduler and move `killed-at` to `claude-manager-now` in the same commit (D7). Verified with a fake-clock test of the scenario "Wait for a session that was just killed to end": it rechecks every 1 s and gives up when the grace period ends.
- [x] 3.5 Add the remote "Emacs keeps responding" test (D8): with an ssh stub that takes 1 s to answer the preflight, the call to resume returns in less than 50 ms and the operation ends afterwards through the CALLBACK. Verified with that test green and by seeing it fail against the synchronous code.

## 4. Local operations (slice 3)

- [x] 4.1 Make `claude agents --json` and `claude stop` asynchronous when resuming locally, with polling by timers and without overlapping queries (D7). Verified with fake-clock tests: it gives up after `--background-stop-wait` s, and a hung query is killed when it exhausts its cap.
- [x] 4.2 Add the local "Emacs keeps responding" test (scenario "Resume a session with a slow `claude`"): with a `claude` that takes 1 s, the call returns in less than 50 ms and the operation ends afterwards through the CALLBACK. Verified with that test green and by seeing it fail against the synchronous code.

## 5. Cleanup (slice 4)

- [x] 5.1 Migrate the test calls to `claude-manager-create` and `claude-manager-resume` to the `claude-manager-test-await` helper, with a script. Verified with `grep` (no call uses the return value as a launched session anymore) and with the suite green.
- [x] 5.2 Remove `claude-manager-remote--run` and `claude-manager-core--run-claude`, and remove the real-timer exception of `claude-manager-remote-core-test-with`. Verified with the suite green on fake timers, with `grep` (no `remote--run ` nor `run-claude` nor `sleep-for` nor `accept-process-output` outside the tests), with `make compile` without warnings and with the suite green.
- [x] 5.3 Repeat the measurement of task 1 and add the before/after table to `baseline.md`. Verified with the call returning in less than 50 ms in all operations.
- [x] 5.4 Manual test on `mac`, resuming a remote session: with the keychain locked, with a background session and with an orphan. In each case check that another buffer can be edited, that the row goes through RETOMANDO and CONFIRMAR, and that `k` cancels without leaving ssh alive. Fix `claude-manager-core--confirm-timeout`. Verified by writing down the result in this task.
  - Partial result (2026-12-18, 57e8224): Emacs without a window with the branch code, its own registry and server, driven with `emacsclient`, against `mac` (Darwin arm64). Editing in another buffer was checked with the return time of each call.
    - Orphan (fake process with `--session-id ID` in its own group): `resume` returned in 2–3 ms; the row went through RETOMANDO and CONFIRMAR with «La conversación sigue activa en mac. ¿Terminarla y retomarla aquí?» (The conversation is still active on mac. Kill it and resume it here?). `k` ended `declined` with «La conversación sigue activa en mac» (The conversation is still active on mac), without touching the process and without live ssh. `R` and yes: DETENIENDO, the orphan ended and the session was relaunched (`ok`).
    - Background (real `claude --bg`): pause with «La conversación sigue en segundo plano (4ceac595) en mac. ¿Detenerla y retomarla aquí?» (The conversation is still in the background on mac. Stop it and resume it here?). `k` ended `declined` with the `claude attach` text and the session stayed in the background. `R` and yes: DETENIENDO, `claude stop` stopped it and the conversation continued as an interactive session in Emacs (`ok`, 0.9 s after `R`).
    - `k` during RETOMANDO: `cancelled` with «Operación cancelada» (Operation cancelled) and without live ssh processes.
    - Also, `CLAUDE_MANAGER_TEST_SSH_HOST=mac`: the test against the real host passed (2 of 2).
    - `claude-manager-core--confirm-timeout` stays at 300 s (the user's decision).
    - Locked keychain: the user accepts it without a manual test (2026-12-18); the automatic tests of the keychain pause cover it (`R` with password, `k` with «No se desbloqueó el llavero de HOST» (The keychain of HOST was not unlocked)).
