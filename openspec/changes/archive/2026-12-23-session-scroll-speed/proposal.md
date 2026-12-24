# Proposal

## Why

In full-screen sessions, Claude Code captures the mouse and advances a single line for each notch of the wheel. Each notch forces Emacs PGTK to repaint the whole window, so going through a conversation costs one repaint per line and feels slow.

Advancing more lines per notch barely changes the cost. In an isolated benchmark (Emacs 31.1 PGTK, 3840×2160, 30 notches at 30 Hz, two runs per case), sending three wheel events per notch, which moves three times as many lines, used 1775-1850 ms of Emacs CPU, compared with 1796-1841 ms with one.

## What Changes

- New user option `claude-manager-scroll-speed`: lines that Claude Code advances for each notch of the wheel, in local and remote sessions.
- Its default value is 3. New and resumed sessions advance 3 lines per notch instead of 1.
- With `nil`, claude-manager sets nothing and whatever the user has configured in Claude Code applies.

Out of scope:
- Batching the terminal reads or the wheel events.
- Reducing the cost of each repaint, which belongs to Emacs PGTK.

## Capabilities

### New Capabilities

### Modified Capabilities
- `session-terminal`: new requirement "Wheel speed".

## Impact

- Code: `claude-manager-hooks.el`, which generates the `--settings` JSON of all sessions.
- Tests: `test/claude-manager-hooks-test.el` and the corresponding remote session ones.
- Docs: the option in `README.md`.
- `~/.claude/settings.json` is not modified, neither local nor remote.
