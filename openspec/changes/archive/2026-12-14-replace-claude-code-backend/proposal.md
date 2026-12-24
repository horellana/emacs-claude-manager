# Proposal

## Why

Sessions run in an eat terminal that is created through claude-code.el. claude-code.el has `claude-code-optimize-window-resize` enabled: when only the height of the window changes, eat resizes its terminal but the process does not find out. In a remote session on `mac` it was measured that eat draws 57 rows while `claude` believes it has 60. That is why the status line below the input is not visible and the input jumps on every redraw.

In addition, the backend depends on claude-code.el internal functions (`claude-code--start`, `claude-code--kill-buffer`, `claude-code--prompt-for-instance-name`) and on a pinned commit of that package. In the exploration, eat without claude-code.el kept the terminal size and the process size in sync, locally and through `ssh -tt`.

## What Changes

- New own terminal backend on eat's public API (`eat-make`, `eat-kill-process`, `eat-term-size`), which implements the current `claude-manager-host-*` contract and passes its contract test.
- The new backend becomes the default. `claude-manager-host-claude-code.el` and its tests are removed. **BREAKING**: claude-manager stops depending on claude-code.el. Its commands (send region, its menu, its shortcuts) and its face `claude-code-repl-face` no longer apply in session buffers.
- Each session's terminal always has the size of the window that shows it, also when only the height changes, in local and remote sessions.
- In a session buffer, `S-RET` inserts a newline in Claude's input and `C-g` sends it Esc.
- A session's buffer is named `*claude-manager:<host>:<directory>*` (without host if local), instead of `*claude:~/:<id>*`. The prefix is no longer `*claude:` because claude-code.el treats any buffer with that prefix as its own.
- Unlimited terminal history and `TERM=xterm-256color` in local sessions, as until now.
- The pinned claude-code.el dependency is removed from `manifest.scm` and from the documentation.

## Capabilities

### New Capabilities
- `session-terminal`: the terminal where each session runs inside Emacs: its size relative to the window, its own keys and the name of its buffer.

### Modified Capabilities

## Impact

- Code: new `claude-manager-host-eat.el`; `claude-manager-host-claude-code.el` is removed. `claude-manager.el` and the choice of default backend change. `core` changes in how it builds the backend: it passes it the buffer label and its fallback is the eat backend (D4). `remote`, `panel` and the registry do not change, and the `host-*` contract stays.
- Tests: the new backend passes `claude-manager-host-contract-define`; the tests of the claude-code.el backend are removed; the pipeline and remote session tests that use the real backend switch to the new one.
- Dependencies: `manifest.scm` no longer includes `emacs-claude-code-pinned`; `eat` becomes a direct dependency. The user's Guix package must remove `emacs-claude-code-pinned`.
- Registry: no format changes. Dead sessions are resumed with the new backend; those alive at upgrade time keep the previous code until Emacs is restarted.
- Documentation: README (requirements, installation, known limitations).
