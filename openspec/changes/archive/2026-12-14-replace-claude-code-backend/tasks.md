# Tasks

## 1. Backend on eat

- [x] 1.1 Create `claude-manager-host-eat.el` with `start`, `buffer`, `live-p`, `kill`, `on-exit` and `exit-status` on an own buffer with `eat-mode` + `eat-exec` (D1, D5), with the exit code saved in the sentinel before the exit functions. Verification: `claude-manager-host-contract-define` instantiated for the new backend passes completely.
- [x] 1.2 Local buffer configuration (D3): `eat-term-name` `xterm-256color`, unlimited history and directory tracking, command history and prompt annotations disabled. Verification: a test checks `TERM=xterm-256color` in the process environment; another writes more lines than the terminal height and checks that the first one is still in the buffer (requirement "Complete terminal history").
- [x] 1.3 Keys (D3): `S-RET` sends `ESC RET` and `C-g` sends Esc, with eat's keymap as parent. Verification: tests with a process that records the received bytes check `\e\r` for `S-RET`, `\e` for `C-g` and `\r` for `RET` (scenarios of "Own keys of a session buffer").
- [x] 1.4 Buffer name (D4): `*claude-manager:<host>:<dir>*` or `*claude-manager:<dir>*`, unique with `generate-new-buffer-name`, and not matching `^\*claude:` case-insensitively. Verification: tests of the scenarios of "Name of a session buffer" (local, remote, two in the same directory without asking) and one that checks the name against that pattern.

## 2. Terminal size

- [x] 2.1 Sync the size on show (D2): when the buffer comes to be shown in a window, make the process size equal to the terminal's. Verification: integration test in interactive Emacs (`-nw` under `script`) with a process that prints `stty size`. It checks that, after creating without showing and then showing, and also after creating and showing in the same command, the process sees eat's size.
- [x] 2.2 Height-only changes. Verification: in the same environment, splitting and joining the window updates the process's rows; repeated with claude-code.el loaded, `claude-code-optimize-window-resize` enabled and a claude-code.el session open, the result does not change (scenario "claude-code.el installed and in use").

## 3. Switch backend and remove claude-code.el

- [x] 3.1 Make the new backend the default in `claude-manager.el` and delete `claude-manager-host-claude-code.el` and its test. The pipeline, `boundary` and remote session tests that used the real backend switch to the new one. Verification: `make test` passes completely; `grep -r 'claude-code[-.]' *.el test/` only finds the independence test of 2.2; `make compile` and `make lint` clean.
- [x] 3.2 Dependencies (D6): `Package-Requires` without `claude-code`, `manifest.scm` without `emacs-claude-code-pinned`. Verification: in `guix shell --pure -m manifest.scm`, `make test` and `make compile` pass without claude-code.el available (scenario "Emacs without claude-code.el"), except the test of 2.2, which is skipped if claude-code.el is not there.
- [x] 3.3 README: requirements and installation without claude-code.el, the breaking change (claude-code.el commands and face, buffer names), `S-RET` and `C-g`, and the note for packagers (remove `emacs-claude-code-pinned`). Verification: the README does not mention claude-code.el except in the migration note.

## 4. Test against the real host

- [x] 4.1 With real `claude` locally and on `mac`: create, show, split and join the window, `S-RET`, `RET`, `C-g`, `k` and `R`. Verification: at each step, `stty -f` on the tty of the remote `claude` gives the same rows and columns as `eat-term-size`; the status line stays visible below the input and the input does not jump on redraw. The result is recorded in design.md. If the input jumps, the scroll function of D3 is added with its own test.
