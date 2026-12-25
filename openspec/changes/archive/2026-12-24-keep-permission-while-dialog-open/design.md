# Design

## Context

Measured with Claude Code 2.1.355, in seconds:

| Parallel tools of the main conversation | Title | Hook |
|---|---|---|
| A slow search starts | `◐` | 6.92 `PreToolUse` |
| A read outside the project needs permission | 7.07 `✳` | 7.05 `PreToolUse`, 7.12 `PermissionRequest` |
| Reminder | | 13.09 `permission_prompt` |
| The search ends | stays `✳` | 13.72 `PostToolUse` |
| The user approves | 21.22 `◐` | 21.32 `PostToolUse` |

In another run a third tool also sent `PreToolUse` and `PostToolUseFailure` with the dialog open.

| Form of an MCP server | Title | Hook |
|---|---|---|
| It opens | `✳` | `Elicitation`, at once |
| Reminder, 6 s later | | `Notification` `elicitation_dialog` |
| Accepted, or closed with Esc | `◐` | `ElicitationResult`, `Notification` `elicitation_response`, `PostToolUse` |

`agent_id` is a common field of the hooks, but these events never carry it: a form opened by a background subagent also came without it, between tool events that did have it.

## Decisions

1. **While the last mark of the title is the idle one, `PreToolUse`, `PostToolUse`, `PostToolUseFailure` and `ElicitationResult` remove no asker.** The title stays `✳` as long as a dialog is open, and its change to `◐` already clears every asker. It holds for the asker the event comes from and for an unknown one.
   - Without any mark (title disabled, or unknown marks) those events remove their asker, as today.
   - The rest of the events do not change: `SubagentStop`, `Stop`, `StopFailure`, `UserPromptSubmit`, `Interrupt`, the end of the process, a resume and a new conversation.
   - The state behind PERMISSION keeps following the events.
   - A fast tool whose `PostToolUse` arrives before the `◐` leaves PERMISSION with the `◐`, milliseconds later, instead of with the event. The test `follows-a-fast-tool-and-the-next-dialog` asked for the opposite and changes in that step.
2. **`Elicitation` counts as `PermissionRequest`, with an asker of its own.** Without `agent_id` the asker is `form` and not the main conversation, because it cannot be known who opened it. `ElicitationResult` removes that asker, and the state behind becomes WORKING.
   - Tool events, `Stop`, `StopFailure`, `UserPromptSubmit` and `SubagentStop` do not remove `form`: otherwise the end of the main turn would hide the form of a background subagent. The change of the title to `◐`, an interruption, the end of the process, a resume and a new conversation do.
3. **The notifications `elicitation_dialog` and `elicitation_url_dialog` count as `permission_prompt`.** The others still change nothing.
4. **The hook of `Elicitation` prints nothing and exits with 0**, which for Claude Code means leaving the answer to the user. The script already does so for every event.
5. **The label stays PERMISSION.** What matters is that Claude is blocked; another state would add a color and a place in the order for the same urgency. `Tool` shows the MCP tool that is running.

## Risks / Trade-offs

- [A dialog closes and no `◐` arrives] → PERMISSION until the turn ends, a new prompt or an interruption. In every case measured the `◐` arrived.
- [Title disabled, and a form closes without `ElicitationResult`] → PERMISSION until an interruption, the end of the process or a new conversation. The alternative was to hide the form of a subagent.
- [Title disabled, and two forms open at once] → The first answer clears both.
