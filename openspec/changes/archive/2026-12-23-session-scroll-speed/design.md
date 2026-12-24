# Design

## Context

Claude Code reads the speed from the environment variable `CLAUDE_CODE_SCROLL_SPEED`. Checked with Claude Code 2.1.355 in eat, counting the lines the screen moves:

| Process environment | `env` in `--settings` | Lines per wheel event |
|---|---|---|
| without the variable | without the key | 1 |
| without the variable | 3 | 3 |
| 5 | 3 | 3 |
| 5 | without the key | 5 |

claude-manager already passes `--settings` to each session, local or remote, and all of them generate that JSON in `claude-manager-hooks-settings-for-command`.

## Goals / Non-Goals

**Goals:**
- A single point in the code for local and remote sessions.

**Non-Goals:**
- Changing the speed of a live session.
- Acting on sessions that do not use full screen: there the wheel moves the Emacs buffer.

## Decisions

1. **The `env` key of the `--settings` JSON.** It works the same locally and over ssh, and complies with the constraint of not touching `~/.claude/settings.json`. Rejected alternatives:
   - A variable in `process-environment`: it does not reach the remote host without also changing the ssh command.
   - Sending several wheel events per notch from Emacs: the effect is the same, but it requires intercepting eat's input.

2. **Default value 3.** It is three times the distance at an almost equal repaint cost. A larger value makes it easier to lose the thread of what is being read.

3. **`nil` omits the `env` key.** Since `--settings` takes precedence over the process environment, omitting it is the only way to respect the value the user already has.

4. **An invalid value is treated as `nil`.** A scroll preference must not prevent launching a session. The option's type already avoids the error in `customize`. The number is passed as a string, which is how it was tested.

## Risks / Trade-offs

- [The user already set `CLAUDE_CODE_SCROLL_SPEED` and the default value overrides it] → the README explains it and says that `nil` respects it.
- [A version of Claude Code ignores or limits the variable] → scrolling stays as Claude Code decides; the session works the same. It has not been checked whether there is a maximum.
- [The `nil` case has not been tested in a remote session] → it uses the same code as locally, where it was measured.

## Migration Plan

There is no data to migrate. Live sessions stay as they are until they are resumed. To revert the behavior it is enough to set the option to `nil`; to revert the change, reverting the commit.
