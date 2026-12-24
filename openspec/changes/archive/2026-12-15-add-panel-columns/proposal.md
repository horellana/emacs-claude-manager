# Proposal

## Why

Today the panel only says *what state* each session is in, not *what it is doing* or *how much it has left*. To decide which session to attend to, the user has to open its buffer and find out which tool is running, whether it delegated work to subagents, whether it is close to compacting the context or which machine it runs on.

## What Changes

- New **Herramienta** (tool) column: the last tool Claude Code started using in the current turn (for example `Bash`, `Edit`). It is empty outside TRABAJANDO and NECESITA-PERMISO.
- New **Subagentes** (subagents) column: how many subagents of the session are running now. It is empty when there are none.
- New **Contexto** (context) column: the percentage of the context window taken by the last finished turn, read from the transcript as best effort. It shows `—` if it cannot be obtained.
- New **Host** column: `local`, or the SSH host name in remote sessions.
- Each session's hooks now also report `SubagentStart` and `SubagentStop`. The payload forwarded to Emacs also includes `tool_name` and `agent_id`.
- Tool, subagents and context are in-memory state: they are not persisted in the registry, and after restarting Emacs they appear empty or as `—`.

## Capabilities

### New Capabilities

(none)

### Modified Capabilities

- `session-panel`: the row shows four more pieces of data (tool, subagents, context and host), and there are new requirements that define where each one comes from and when it is emptied.

## Impact

- `bin/claude-manager-hook`: the `jq` filter forwards `tool_name` and `agent_id`.
- `claude-manager-hooks.el`: the `SubagentStart` and `SubagentStop` events are added.
- `claude-manager-events.el` and `claude-manager-model.el`: the event parsing and the new session fields, in memory only. The panel is also redrawn when these fields change, not only when the state changes.
- `claude-manager-naming.el`, `claude-manager-core.el` and `claude-manager-remote.el`: read the token usage from the transcript together with the title, locally and over SSH.
- `claude-manager-panel.el`: four new columns in `tabulated-list-format`.
- The format of the persisted registry does not change.
- Compatibility: Emacs must accept payloads without the new fields, for example those from a hook launched before upgrading.
