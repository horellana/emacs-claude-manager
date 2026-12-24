# Design

## Context

Claude Code 2.1.345 and later sends `context_window.context_window_size` in `PreToolUse`, `PostToolUse`, `PermissionRequest`, `Stop` and `SubagentStop` (code.claude.com/docs/en/hooks, and the captures in `test/fixtures/hooks`). `UserPromptSubmit` and `Notification` do not carry it. The tokens still come from the transcript, read after `Stop` or `StopFailure`.

## Goals / Non-Goals

**Goals:** a correct percentage for any model, present or future, without a table to maintain.

**Non-Goals:** measuring against the auto-compact window, which can be smaller and is not in the event.

## Decisions

1. **The script sends the size flat, as `context_window_size` inside `event`.** The rest of the object is dropped, like every other field the package does not use. Something other than a number is omitted and the event still goes out.
2. **Emacs accepts only an integer between 1 and 100,000,000.** Any other value counts as absent and the event still applies, as with an invalid `transcript_path`: losing a state change is worse than losing a percentage.
3. **The last size is kept in memory in the session.** Events without it, such as `StopFailure`, use the last one. A subagent may run on another model, so the size of an event with `agent_id`, or of `SubagentStop`, is ignored. A new conversation id does not clear it: the next event brings it again.
4. **The size of the event wins over the options.** It is the real one; the options are a guess for when it is missing. Rejected: letting the options win, because anyone who copied the documented defaults would keep the wrong percentage.
5. **The default becomes 1,000,000, with the 200,000 models listed**: Claude 3, Haiku 4.5, and Opus and Sonnet 4, 4.1 and 4.5, with or without a date. `[1m]` stays first in the list.
6. **The test starts from the captured `stop.json`**, through the script and the decoder, not from an assumed window.

## Risks / Trade-offs

- [Claude Code before 2.1.345 may use a smaller window than the model allows] → The options still apply there and can be set.
