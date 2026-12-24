# Design

## Context

- `bin/claude-manager-hook` reduces the payload with `jq` to `hook_event_name`, `session_id`, `notification_type`, `reason` and `transcript_path`, and passes it to Emacs in base64. Locally the script runs from the package. Remotely, its text is embedded in `--settings` **when launching** the session: a session that was already alive keeps the script and the event list it was launched with.
- `claude-manager-state-next` is a pure function. Events it does not recognize do not change the state. `claude-manager-events-apply` only notifies the subscribers and redraws when the state (or the Claude id) changes.
- The title is read from the end of the transcript (64 KiB) in an idle timer after `Stop`/`StopFailure`, and only if the session has no manual name. Remotely it is read with `tail -c` over SSH, asynchronously and with a 15 s timeout.
- Verified on the installed `claude` 2.1.346:
  - The binary knows `SubagentStart`, `SubagentStop`, `agent_id` and `permission_mode`.
  - In a real transcript, the last `type: "assistant"` entry with `isSidechain: false` carries `message.usage` with `input_tokens`, `cache_creation_input_tokens`, `cache_read_input_tokens` and `output_tokens`, as well as `message.model` and `requestedModel`.
  - Subagent transcripts go in separate files (`<session>/subagents/agent-*.jsonl`).

## Goals / Non-Goals

**Goals:**
- Four new columns without adding processes or file reads per event: the tool and the subagents come from the hook payload, and the context is read in the same read already done for the title.
- Not blocking Emacs. The hook handler only has in-memory assignments.

**Non-Goals:**
- Persisting tool, subagents or context. The registry format does not change.
- Configurable or user-selectable columns.
- Counting accumulated tokens or computing cost.
- Counting background shells.

## Decisions

### D1. New session fields, in memory only
`tool`, `subagents` (list of active `agent_id`s) and `context` (integer percentage or nil) are added to `claude-manager-session`, just as `lost-connection` already exists. The registry neither writes nor reads them.
*Rejected alternative:* persisting `context`. It forces versioning the registry format for a value that becomes stale as soon as the session is resumed.

### D2. Tool: the last `PreToolUse`, cleared by the end of the turn
- `PreToolUse` assigns `tool_name`. `PermissionRequest` also assigns it when it carries `tool_name`, to cover a permission requested without a previously seen `PreToolUse`.
- `UserPromptSubmit`, `Stop`, `StopFailure`, `Interrupt`, `SessionEnd` and the death of the process clear it.
- The panel only shows it in TRABAJANDO and NECESITA-PERMISO, so an inconsistent state never shows a tool in ESPERA.
- It is not cleared on `PostToolUse`: with tools in parallel, the end of one would clear the one still running, and the column would flicker between calls.
- Subagent tools also fire `PreToolUse` (they arrive with `agent_id`) and are also shown: it is what the session is doing.

### D3. Subagents: set of `agent_id`
- `SubagentStart` adds the `agent_id` to the set and `SubagentStop` removes it. What is shown is the number of ids.
- A set, and not a counter, means a duplicate event does not count twice and a `Stop` without its `Start` does not leave the value negative. This meets the at-least-once delivery rule: the effect is idempotent.
- An event without `agent_id` is ignored.
- The set is emptied when the process dies and when the conversation id changes (`/clear`, resuming another conversation).
- An event that arrives with the session MUERTA changes neither the tool nor the subagents. Hooks are delivered with a detached `emacsclient`, so they can arrive after the process has died. User decision.
- The two events are added to `claude-manager-hooks--events` without a matcher. They do not change the state, because `claude-manager-state-next` falls into its default branch.

### D4. Redraw also without a state change
`claude-manager-events-apply` today redraws only if the state changes. It now also redraws if any of the D1 fields changed, with the same deferred and coalesced `schedule-redraw`. The subscribers of `session-event-functions` do not change: they are still notified only when the state or the id changes.

### D5. Context: same read as the title
- The read of the end of the transcript now returns the title **and** the last main `usage`, that is, that of the last `assistant` entry with `isSidechain` other than `true`.
- Context = `input_tokens + cache_creation_input_tokens + cache_read_input_tokens`. `output_tokens` is not added: it enters the next turn's window as part of the input.
- Percentage = `round(100 * context / window)`, bounded between 0 and 100.
- The read is scheduled on every `Stop`/`StopFailure`, also with a manual name. In that case the title is ignored and the context is used.
- **Window and filtering (revised after the manual test).** In a real `mac` session, Claude Code wrote an `attachment` of about 100 KB after the assistant's last response. With a 64 KiB window that response fell outside and Ctx stayed at `—`. So, user decision:
  - The window becomes the last **2 MiB** of the transcript.
  - Only the lines that contain `"type":"assistant"` or `"type":"ai-title"` matter; the rest (attachments, `system`, etc.) are discarded without parsing. It is enough for the text to appear in the line: the JSON is validated afterwards, so a false positive does no harm.
  - **Remote:** a single SSH call with the same timeout, and the filtering happens on the host. The command runs two filters in a row, one per type, first the `assistant` one and last the `ai-title` one:
    - `tail -c 2097152 PATH | LC_ALL=C grep -a '"type":"assistant"' | tail -n 200`
    - `tail -c 2097152 PATH | LC_ALL=C grep -a '"type":"ai-title"' | tail -n 1`

    Each type has its own limit. With a single shared one, the subagents' `progress` lines (which nest `"type":"assistant"`) could push out the title or the main usage. The title goes last: if the output fills the whole window, the rule of discarding the first line can only remove the oldest `assistant` line and never the title. Apart from that, the order does not matter, because title and usage are searched separately. `LC_ALL=C` and `-a` make grep treat the file as bytes, so a first line cut in the middle of a UTF-8 character does not make it silence the rest; this matters on macOS (BSD grep) and on old GNU grep. There is still at most one read in flight per session.
  - **Local:** the last 2 MiB are read and the lines are walked from the end. Only those containing those texts are parsed as JSON, and it stops once it has title and usage.
  - The first line of the window is discarded if the window starts in the middle of a line, as before.
  - It depends on Claude Code writing the JSON without spaces (`"type":"assistant"`). If that changes, nothing is found and the last value is kept, like any other best-effort failure.
- Entries with `message.model` equal to `"<synthetic>"` are skipped. Claude Code writes them after an API error, with all tokens at 0; counting them would make Ctx drop to 0% after a failed turn. User decision.
- If there is no `usage` in the last 2 MiB or the read fails, `context` keeps its value.
*Rejected alternative:* reading the transcript on every `PostToolUse` for a fresher value. It does a file read or an SSH round trip per tool, for little gain.

### D6. Configurable context window
`defcustom claude-manager-context-windows`: a list of `(REGEXP . TOKENS)` pairs that is compared against `requestedModel` and, if there is none, against `message.model`; the first match wins. Default value: `(("\\[1m\\]" . 1000000))`, plus `claude-manager-context-window-default` = 200000.
It is configurable because the window size does not appear in the transcript and changes with each model.

### D7. Host
It is derived from `dir` when drawing, without new state: `claude-manager-remote--parse` gives `:host` in remote sessions, and `local` in the others. If parsing fails on a saved path, `?` is shown and the panel does not break.

### D8. Payload compatibility
A missing `tool_name` or `agent_id` field is nil and does nothing. This keeps working:
- remote sessions launched before upgrading, which use the old embedded script and do not send `SubagentStart`/`SubagentStop`;
- live local sessions, whose `--settings` does not include the new events.

Those sessions simply do not show subagents until they are resumed.

### D9. Columns
`tabulated-list-format` becomes: Estado 12, Nombre 30, Tags 20, Tiempo 6, Herr. 10, Sub 3, Ctx 4, Host 10 (Estado = state, Nombre = name, Tiempo = time, Herr. = tool).
- The context is shown as `NN%` or `—`.
- The subagents as a number, or empty when zero.

## Risks / Trade-offs

- [The transcript format (`usage`, `isSidechain`, `requestedModel`) is internal and may change] → Best-effort read, with a fallback value (last known or `—`) and tests with real fixtures.
- [If the configured window is wrong, the percentage misleads] → The value is in a `defcustom` documented in the README.
- [If a `SubagentStop` is lost, the row keeps 1 extra subagent until the process dies or the conversation changes] → Accepted. Adding a time-based expiry would complicate the design without a real case asking for it.
- [One `PreToolUse` per tool implies one redraw per tool] → They are already coalesced by `schedule-redraw`, so there is no relevant new cost.
- [Eight columns do not fit in narrow windows] → The name is the widest column and `tabulated-list` truncates it. Making the columns configurable is out of this change.

## Migration Plan

There is no data migration. On upgrade, live sessions behave like this (D8):
- All of them show the context from their next `Stop`, the host immediately and the subagents only once relaunched.
- Local ones show the tool immediately, because they run the script from the package.
- Remote ones show the tool only once resumed, because they carry the old embedded script. To go back, reverting the commit is enough, because the registry does not change.
