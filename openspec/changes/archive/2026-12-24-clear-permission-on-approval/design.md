# Design

## Context

No hook runs when a dialog is approved: the next one is `PostToolUse`, after the tool. Measured with Claude Code 2.1.355, in a terminal with `TERM=eat-truecolor`:

| Moment | Terminal title | Hook |
|---|---|---|
| Working | `◐ TITLE` | |
| The dialog opens | `✳ TITLE`, from 50 ms before to 30 ms after the hook | `PermissionRequest` |
| 6 s without an answer | no change | `Notification` `permission_prompt`, without `agent_id` even if a subagent asked |
| Keys that do not close the dialog | no change | none, and `permission_prompt` does not run again |
| Approved | `◐ TITLE`, 20 to 70 ms later | none |
| Approved, with another dialog in the queue | stays `✳` | none |
| The main conversation works while the dialog of a subagent waits | stays `✳` | `UserPromptSubmit`, `Stop` |
| The tool ends | | `PostToolUse`, with the `agent_id` of the subagent |

While a dialog of the main conversation was open, a subagent kept sending `PreToolUse` and `PostToolUse`. While the dialog of a background subagent was open, the main conversation sent `Stop`, and later `UserPromptSubmit` when another subagent ended.

## Goals / Non-Goals

**Goals:** never hide a waiting dialog; clear the warning at once when it is answered.

**Non-Goals:** telling apart two dialogs of the same conversation, because `PermissionRequest` carries no tool id.

## Decisions

1. **The title clears PERMISSION**: a change from the idle mark `✳` to a working mark (`◐`, `◑`, `◒`, `◓`) moves a session in PERMISSION to WORKING and forgets every asker. The title travels through the terminal, so it also works over SSH.
   - Rejected: reading the keys the user types. A digit typed as text does not close the dialog and `permission_prompt` does not run again, so the row would say WORKING with Claude blocked (measured).
   - It must be a change from `✳`: hooks and titles arrive by different routes and an old `◐` can arrive after the `PermissionRequest`.
   - Any other mark, or a title without a mark, does nothing: if Claude Code changes its marks, the behavior is that of today.
   - Such titles do not make the package forget the last known mark either. A new process starts without one.
   - In a session that is not in PERMISSION the mark does nothing to the state.
2. **The session keeps who is asking**, in memory: the main conversation or the `agent_id`. The session is in PERMISSION while there is any.
   - `PermissionRequest` adds its asker.
   - `PreToolUse`, `PostToolUse` and `PostToolUseFailure` remove only the asker they come from; `SubagentStop`, its subagent; `Stop`, `StopFailure` and `UserPromptSubmit`, only the main conversation.
   - `Interrupt`, the end of the process, a resume and a change of conversation id remove all.
   - `permission_prompt` with an asker already known changes nothing. With none known it puts the session in PERMISSION with an unknown asker, which any of those events removes, as today, except `SubagentStop`, which does not remove it today either.
3. **The state behind PERMISSION is kept**: what the state would be without the askers, by the current table. When an event removes the last asker, the session takes it. This way a main turn that ended while a subagent waited is shown as DONE afterwards. `Stop` with the buffer visible gives IDLE, as today; visiting the session while it is in PERMISSION turns a DONE behind it into IDLE.
4. **`claude-manager-state-next` stays a pure function** and its table does not change for a session with a single asker.

## Risks / Trade-offs

- [Claude Code changes the marks, or the user disables the title] → The warning clears when the tool ends, as today.
- [A subagent is denied and sends nothing] → `SubagentStop`, or the title when work resumes, removes it.
- [A `◐` delayed on its way arrives after the next dialog has opened] → The row says WORKING until `permission_prompt` arrives, about 6 s later. It needs a delay longer than the tool that was approved; accepted.
- [The Tool column shows the last tool started, which may be the one of a subagent and not the one waiting] → It is what "Current tool" says; not changed here.
