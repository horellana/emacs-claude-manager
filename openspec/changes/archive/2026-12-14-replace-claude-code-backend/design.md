# Design

## Context

The motivation is in proposal.md. The current state that shapes the approach:

- `core` talks to the terminal only through the `claude-manager-host-*` contract (`start`, `buffer`, `live-p`, `kill`, `on-exit`, `exit-status`). Its only real implementation is `claude-manager-host-claude-code.el`, which calls `claude-code--start` with `cl-letf` over `claude-code--directory` and `claude-code--prompt-for-instance-name`, and kills with `claude-code--kill-buffer`. Remote sessions use the same backend with `ssh` as the program.
- `test/claude-manager-host-contract.el` defines the contract as integration tests that each backend instantiates with `claude-manager-host-contract-define`. The fake test backend already passes it.
- What `claude-code--start` does with eat today: `eat-make`, `eat-term-name` = `xterm-256color`, unlimited history, disables eat's directory tracking and prompt annotations, its own scroll function (`recenter -1`), a bell that notifies, `S-RET` and `C-g` in a local keymap, remapped faces and `buffer-face-set` with `claude-code-repl-face`, a `sleep-for 0.1` and showing the buffer.
- The size adjustment of claude-code.el is a global `advice` on `eat--adjust-process-window-size`. It applies to every buffer whose name matches `^\*claude:`, case-insensitively.
- Measured in the exploration (Emacs `-nw`, eat 0.9.4, without claude-code.el), with a process that prints `stty size`:
  - with the buffer shown, splitting and joining the window updates the process's rows, locally and through `ssh -tt mac`;
  - a session that starts without being shown and is shown later sees the window size;
  - created and shown in the same command, the process stayed at 24×80 until the next window change.

## Goals / Non-Goals

**Goals:**
- A backend on eat's public API that passes the contract test without changing the contract.
- That an installed claude-code.el, with or without its own sessions open, does not affect claude-manager sessions.

**Non-Goals:**
- Supporting vterm or another terminal: the contract would allow it, but there is no second terminal asking for it.
- Reproducing claude-code.el's commands (send region or file, its transient menu) or its bell notification: the panel already warns with PERMISO and TERMINÓ.
- Keeping the claude-code.el backend as a configurable alternative.

## Decisions

### D1. Create the terminal with `eat-mode` + `eat-exec` on an own buffer
The backend creates the buffer with a unique name (D4), enables `eat-mode`, sets the local variables (D3) and calls `eat-exec` with the program and the arguments. `eat-exec-hook` still serves to capture the process as soon as it exists, as today.
- **Alternative: `eat-make`.** It names the buffer `*NAME*` and reuses a buffer that already has a process. The local variables that `eat-exec` reads (such as `TERM`) would have to be set before the buffer exists. Rejected for that reason.

### D2. Size: eat's own adjustment, plus an explicit sync on show
The adjustment function that eat registers on the process (`adjust-window-size-function`) is used. The session still starts without being shown. In addition, when a session's buffer comes to be shown in a window (local `window-buffer-change-functions`), the backend makes the process size equal to the terminal's with `set-process-window-size`. That covers the measured case of creating and showing in the same command.
- **Chosen mechanism (implementation).** The wrapper with which `eat-exec` launches the program (`sh -c "stty rows 24 columns 80 sane; exec …"`) overwrites a size set right when creating and showing (T23: the process stayed at 24×80). There is no event for the end of the wrapper, and waiting for the program's first output does not work with programs that are silent on startup. So, besides the hook on show, the backend makes the size equal again with two timers (0.3 s and 2 s after startup), which do not block Emacs. Each sync checks that the process is still alive (T27) and uses `eat-term-size`.
- **Alternative: remove claude-code.el's `advice` on load.** It would change the behavior of the user's sessions in claude-code.el. Rejected.
- **Alternative: rely only on eat's adjustment.** It leaves the case of creating and showing in the same command at 24×80 until the first window change.

### D3. Local buffer configuration
- `eat-term-name` = `xterm-256color`. In remote sessions it changes nothing: the remote script already sets `TERM` and `COLORTERM`.
- Unlimited history (`eat-term-scrollback-size` nil).
- eat's directory tracking, command history and prompt annotations disabled.
- `process-adaptive-read-buffering` nil when creating the process, to avoid flicker.
- Local keymap with eat's as parent: `S-RET` sends `ESC RET` (newline in Claude Code's input) and `C-g` sends Esc.
- No own scroll function and no `sleep-for`: with the correct size eat's scrolling is enough, and a `sleep-for` would block Emacs. If when testing against `mac` the input does not stay fixed at the bottom, the scroll function is added in a separate task, with its measurement.
- No own font face in this version.

### D4. Buffer name
`*claude-manager:<place>*`, with `<place>` = `<host>:<directory name>` for remote sessions and `<directory name>` for local ones. A buffer with the same name is distinguished with `generate-new-buffer-name` (`<2>`). The name does not start with `*claude:`, so claude-code.el's `advice` does not touch it (independence requirement).
- **Alternative: `*claude:…*`.** It was shorter, but it fell under claude-code.el's `advice`.
- `<host>` is the host without user or port (`/ssh:hector@mac#2222:/x/proj` → `mac`), the same key the password cache uses.
- The backend receives `<place>` in a constructor slot (`:label`). `core` already builds one backend per remote launch and passes it `:label "<host>:<dir>"`. For local sessions, the backend uses the name of `dir`. The `host-*` contract does not change. That is why `core` does change, although the proposal said it did not: it builds the backend with the label, and its fallback, when `claude-manager-default-backend-function` is nil, becomes the eat backend.
  - **Rejected alternatives:** a new argument in `claude-manager-host-start` (it would change the contract) and a dynamic variable around `host-start` (hidden coupling).
- The buffer of a session that ends on its own is kept (eat's default behavior). When that session is resumed, the new buffer gets a `<2>` suffix.

### D5. Kill
`kill` calls `eat-kill-process` and kills the buffer, the same as the current backend but without `claude-code--kill-buffer`. The 12 s wait for remote sessions in `core` does not change.

### D6. Dependencies and backend choice
- `claude-manager.el` requires the new backend, which sets `claude-manager-default-backend-function`.
- `claude-manager-host-claude-code.el` is deleted.
- `manifest.scm` removes `emacs-claude-code-pinned` and keeps `emacs-eat`.
- The `Package-Requires` header changes `claude-code` to `eat`.

### D7. Test with claude-code.el installed
The test for the scenario "claude-code.el installed and in use" is run once, before removing claude-code.el from the manifest (3.2). The result is recorded here. Afterwards, the test is skipped, because claude-code.el is no longer available.

Result (2026-12-14, before removing claude-code.el from the manifest): the test `claude-manager-host-eat-nw-height-changes-are-followed-with-the-old-package-loaded-and-in-use` passes with claude-code.el loaded, `claude-code-optimize-window-resize` enabled and a claude-code.el session open. Rows×columns measured, equal for the process, eat and the window: full 37×118, split 18×118, joined 37×118.

## Risks / Trade-offs

- [claude-code.el's commands and face are lost in these buffers.] → Documented in the README as a breaking change. The user confirmed that they only use `S-RET` and `C-g`, which are replicated.
- [eat does not expose its size adjustment as public API; if it changes, D2 could break.] → The contract test and an integration test measure rows with `stty size` inside the terminal.
- [Without claude-code.el's scroll function, eat could scroll the window differently on redraw.] → It is checked against `mac` in the manual test. The function is added only if needed (D3).
- [Sessions alive at upgrade time keep the previously loaded code.] → Only until Emacs is restarted. The registry stores nothing about the backend.

## Test against the real host (task 4.1)

Run on 2026-12-14 with real `claude` 2.1.346, in Emacs `-nw` under `script` (50×160 terminal). A test script ran the steps with the package commands (`claude-manager-create`, `-kill`, `-resume`) and with the keys sent by `execute-kbd-macro`. It used its own registry and Emacs server. Local session in `~/Projects/cv-maker` and remote one in `/ssh:mac:/Users/hector/work/synapse`. The process size was measured with `stty -F` on its tty locally and with `stty -f` on the tty of the remote `claude` on `mac`.

| Step | Local: process / eat / window | `mac`: process / eat / window |
|------|-------------------------------|-------------------------------|
| Create without showing, then show | 47×158 in all three | 47×158 in all three |
| Split the window (height only) | 23×158 in all three | 23×158 in all three |
| Join | 47×158 in all three | 47×158 in all three |
| Split side by side | 47×77 in all three | 47×77 in all three |
| Join | 47×158 in all three | 47×158 in all three |
| Resume (`R`) after `k` | 47×158 in all three | 47×158 in all three |

- Buffer name: `*claude-manager:cv-maker*` and `*claude-manager:mac:synapse*`. After killing and resuming, the same name, without suffix. The previous buffer no longer exists after `k`.
- `S-RET`: the input stays on two lines (`hola` / `mundo`), not sent, and the session stays in `idle`.
- `RET`: the session moves to TRABAJANDO, Claude responds and goes back to `idle`.
- `C-g` during a long turn: Claude shows "Interrupted" and the session goes back to `idle`.
- The status line and the mode always stay in the last rows of the window, below the input, in all steps and sizes.
- The input does not jump: during the turns the window start and the cursor row were sampled every 0.2 s. They were constant (start 1, row 44) locally and on `mac`. The scroll function of D3 is not needed.

## Migration Plan

- Update the package: `emacs-claude-code-pinned` is removed from the repo's `manifest.scm` and from the user's Guix package.
- Restart Emacs. MUERTA sessions are resumed with the new backend.
- Rollback: revert the PR. The registry is compatible both ways.
