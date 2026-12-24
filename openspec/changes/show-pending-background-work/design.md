# Design

## Context

Claude Code sends in `Stop` the list `background_tasks`, empty when there is nothing. Its types are `shell`, `subagent`, `monitor`, `workflow`, `teammate`, `cloud session`, `MCP task` and others. Measured with 2.1.355:

- With a command in the background: `Stop` with one `shell`; when the command ended, `UserPromptSubmit` and a new turn.
- With a subagent: `Stop` with one `subagent`; `SubagentStop`, where the subagent that ends still appears in the list; 0.15 s later, `UserPromptSubmit`; at the end, `Stop` with an empty list.

The notification `idle_prompt` arrives about 60 s after Claude Code finishes, only if the user has not typed and no background agent is running.

## Decisions

1. **The script sends two numbers instead of the list**: `pending_agents`, with the tasks of type `subagent` or `workflow`, and `pending_tasks`, with the rest. The texts of the tasks (commands, descriptions) do not leave the hook script, and the line stays short. If `background_tasks` is not a list, neither is sent and the event goes out all the same.
   - `subagent` and `workflow` end by themselves. A command may be a server that never ends, and a teammate or a monitor may wait for hours: with those WORKING would be a lie.
2. **Emacs accepts integers from 0 to 10000**; another value counts as absent.
3. **Only `Stop` and `StopFailure` use them.** `SubagentStop` also carries the list, but with the subagent that ends in it.
4. **A `Stop` with `pending_agents` greater than zero gives WORKING**, also with the buffer visible. It is a rule of `claude-manager-state-next`, so it also holds for the state behind PERMISSION. WORKING remains until the next `Stop`, an interruption or decision 6.
   - The last `SubagentStop` does not give DONE: Claude Code resumes at once and the row would flicker.
5. **`pending_tasks` is kept in memory in the session** and shown in the state cell as `DONE +N` and `IDLE +N`, with the explanation in the tooltip. The other states do not show it. Each `Stop` that brings the number replaces it; the end of the process and a new conversation clear it.
   - It changes neither the order, nor the colors, nor what the indicator counts: the turn did end.
6. **`idle_prompt` moves WORKING to DONE** (IDLE with the buffer visible) and changes no other state. It is the way out if the agents end and Claude Code does not resume.
7. **Every `Stop` and `StopFailure` notifies the subscribers**, also without a change of state: otherwise a turn that ends in WORKING would update neither the title nor `Ctx`. Today it is done only for PERMISSION.
8. **`session_crons` is not used**: a scheduled wake-up does not mean that something is running.

## Risks / Trade-offs

- [The user stops a command by hand: no event arrives] → The mark goes away at the end of the next turn.
- [Claude Code adds a type] → It counts as a task: DONE with the mark.
