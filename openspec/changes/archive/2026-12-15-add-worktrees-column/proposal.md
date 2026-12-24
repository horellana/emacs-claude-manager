# Proposal

## Why

Claude Code creates git worktrees in `<repo>/.claude/worktrees/` (with `claude --worktree`, `/batch` and agents with `isolation: worktree`). Those worktrees pile up and take disk space: each one is a copy of the working tree, often with `node_modules` or `target`. Today the panel does not show them, so the user does not know how many there are or how much they take until checking the disk by hand.

## What Changes

- New `WT` column in the panel. It shows how many Claude Code worktrees the session's repo has and how much disk they take in total, for example `3 1.2G`.
- The value is **per repo**: all the sessions of the same repo show the same value. The session whose directory is itself one of those worktrees is marked with `*`.
- Only worktrees registered in git under `<repo>/.claude/worktrees/` that are not marked as prunable count. Neither the main worktree nor worktrees created in other paths count.
- The computation is asynchronous and is triggered after `Stop`, `SubagentStop` and `SessionEnd`, with a minimum interval of 60 s per repo, and also with the manual refresh `g`.
  - It has a 30 s timeout. If it fails or exceeds it, the last value is kept, marked with `?`.
  - In remote sessions it runs over ssh, without TRAMP.
- New asynchronous core to run commands on the remote host. The current synchronous function (`claude-manager-remote--run`) becomes a wrapper around it, with the same contract.
- Out of scope:
  - Migrating the interactive flows (preflight, killing the orphan conversation, verifying the password) to asynchronous. It will go in a separate change.
  - Attributing the worktrees to the exact session that created them.

## Capabilities

### New Capabilities

None.

### Modified Capabilities

- `session-panel`:
  - the row includes the worktrees column;
  - new requirement "Repo worktrees", which defines what is counted, when it is recomputed, the format and the behavior on failures.
- `remote-sessions`:
  - the worktrees computation of a remote session is done on the remote host without synchronous I/O;
  - it gives the same result on GNU and BSD/macOS hosts.

## Impact

- `claude-manager-panel.el`: table format (new `WT` column, width 8) and entries.
- New module or functions for the worktrees computation:
  - the POSIX `sh` script;
  - the parser of its output;
  - the cache by (host, git-common-dir);
  - the minimum interval and the recomputation queue;
  - the size formatting.
- `claude-manager-events.el`: the `Stop`, `SubagentStop` and `SessionEnd` events mark the repo for recomputation.
- `claude-manager-remote.el`: new `claude-manager-remote--run-async`; `claude-manager-remote--run` becomes a synchronous wrapper around it.
- `claude-manager-commands.el`: `claude-manager-refresh` (`g`) forces the recomputation.
- External dependencies, best effort only:
  - `git` and `du` on the machine where the repo lives;
  - if they are missing, the column stays empty or shows `?`;
  - they are not added to the mandatory preflight checks.
- It changes neither the Claude Code configuration nor the injected hooks. The `WorktreeCreate` and `WorktreeRemove` hooks are not used.
