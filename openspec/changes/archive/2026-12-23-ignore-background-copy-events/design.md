# Design

## Context

The hook receives the row's identifier (`emacs_id`) as an argument and sends each event to the channel. `claude-manager-events-receive` saves the event's `session_id` as the row's `claude-session-id` if it is different. That way `/clear`, which changes conversation within the same process, is followed, but the id of any copy that inherits the hook is also accepted.

It was measured with a test hook in a local session (Claude Code 2.1.355, 2026-12-23), noting event, id and environment variable names:

| Origin of the event | `session_id` | `CLAUDE_JOB_DIR` |
|---|---|---|
| Foreground session | the session's | absent |
| The same one, after `/clear` | new | absent |
| `/fork` copy | new | defined |
| `/background` copy | new | defined |
| The same terminal after `←` and `esc` | new | defined |

The last row was found by the review of the first design, which discarded every event with `CLAUDE_JOB_DIR`: the row would have stayed frozen while the user kept working in it. The `state.json` of that directory was then measured, locally (2.1.355) and on `mac` (2.1.357): that of a fork has the key `forkParentSessionId` already in its first event; that of `/background`, that of `←` and the latter after `/clear` do not have it.

The copies also inherit the environment of the original session. The Claude Code documentation says that `CLAUDE_JOB_DIR` is defined in each background session and is inherited by the shell commands it runs. It does not mention hooks explicitly.

## Goals / Non-Goals

**Goals:**
- That a fork does not change the row it came from.
- That the row always follows the conversation of its terminal, also after `←`.
- Not losing the tracking of `/clear`, `/resume`, `/branch` and `/background`.

**Non-Goals:**
- Showing background copies in the panel as their own rows.
- Fixing the id of rows that already have it changed by a copy.
- Discarding the events of a new agent launched from the agent view in the row's terminal. They also inherit the hook (seen in the manual test). Their `state.json` is told apart by `template`, but if that value changed the row would freeze after `←`; it is left for another change.

## Decisions

1. **Discard forks in the hook, by `forkParentSessionId`.** If `CLAUDE_JOB_DIR` is defined and not empty, and the object in `$CLAUDE_JOB_DIR/state.json` has a `forkParentSessionId` that is a non-empty string, the script exits with 0 without opening the channel. It reads it with the `jq` and `timeout` it already receives as arguments, with a limit of 2 s, and compares the output instead of the exit code, because `jq -e` 1.6 gives 0 with an empty file. In any other case (no directory, no file, unreadable JSON, without the key) it sends the event: a row that follows a copy, as until now, is preferable to a frozen row. It is close to the origin, works the same locally and remotely, and does not change the format of the messages. Rejected alternatives:
   - Discarding every event with `CLAUDE_JOB_DIR`: freezes the row after `←`.
   - Searching the transcripts for the `continued-in` entry that leads to the copy: all those in the directory have to be scanned on each event of a fork.
   - Registering `SessionStart` and discarding `source: "fork"`: `/branch`, `/background` and `←` also emit it.
   - Accepting a new id only after a `SessionEnd` with reason `clear` or `resume`: events can arrive out of order, because each one travels in its own `nc`.
   - Comparing the process chain with the terminal's pid: the `claude` of a fork may be a descendant of the original one, and remotely Emacs does not know the pid.

2. **Launch without `CLAUDE_JOB_DIR`.** The terminal removes the variable from the environment of the process it starts. Without this, an Emacs started from a fork would pass it to all its sessions and none would send events. Remotely it is not needed: `sshd` gives a new environment.

## Risks / Trade-offs

- [`state.json` and `forkParentSessionId` are internal to Claude Code and may change] → Best effort: if they are missing, the fork's events arrive again, which is the previous behavior. The manual test checks it with the installed version.
- [One read of `state.json` for each event of a background session] → It is a small file and one more `jq`; foreground sessions do not do it.
- [If the user opens a fork inside the row's terminal, from the agent view, its events do not arrive] → The row represents the original conversation. It is documented.
