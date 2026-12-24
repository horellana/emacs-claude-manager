# Design

## Context

The hook already discards forks: it reads `$CLAUDE_JOB_DIR/state.json` and exits if it has a `forkParentSessionId` that is a non-empty string. What it cannot read or does not recognize, it sends.

The `state.json` was measured at each `UserPromptSubmit` and `Stop`, with a probe in throwaway sessions, locally (Claude Code 2.1.355) and on `mac` (2.1.357), on 2026-12-23. Both machines gave the same, from the first event:

| Origin of the event | `template` | `interactiveLineage` | `forkParentSessionId` |
|---|---|---|---|
| Foreground session | no directory | no directory | no directory |
| The same one after `←` and going back, and after `/branch` | `bg` | `true` | absent |
| Agent launched from the view | `claude` | absent | absent |
| Agent launched with `@Explore` | `claude` | absent | absent |
| `/fork` fork (locally only) | `bg` | `true` | present |

Agents launched after opening the view with `claude agents --agent TIPO` were not measured, nor were these two fields in a `/background` copy.

## Goals / Non-Goals

**Goals:**
- That an agent launched from the view does not change the row.
- That the row never freezes while the user is working in their session.

**Non-Goals:**
- Showing those agents in the panel.
- Having the row follow an agent that the user opens inside its terminal: it represents the session it was created with.
- Fixing rows whose conversation an agent already changed.

## Decisions

1. **Require two signals.** The hook discards the event if `template` is a non-empty string other than `bg` and in addition `interactiveLineage` is not `true`. The `forkParentSessionId` rule does not change; it is enough for one of the two to hold. The two possible errors do not cost the same: sending too much changes a row's id, as today; discarding too much freezes it while one is working in it. With two signals, if Claude Code changes only one, the event is sent. Rejected alternatives:
   - Only `template`: if `bg` changed its name, all rows would freeze after `←`.
   - Only the absence of `interactiveLineage`: if the field disappeared, the same would happen.
   - `template` equal to `claude`: it would not cover a template with another name.

2. **A single read.** Both rules go in the same `jq` filter, with the 2 s limit that already exists, so there are no new processes.

## Risks / Trade-offs

- [`template` and `interactiveLineage` are internal to Claude Code] → If `template` is missing, the event is sent. The manual test checks both cases with the installed version.
- [If both fields changed at once, the row would freeze after `←`] → Accepted: it is unlikely, and it is noticed because the row stops changing. It is fixed by resuming the session, which returns to the foreground.
- [If the user opens the agent in the row's terminal, the row does not show its activity] → The same as with a fork. It is documented.
- [If a `/background` copy did not have these values, its events would be discarded] → The row is already MUERTA (dead), and on resuming the copy is found through `continued-in`. It is checked in the manual test.
