# Proposal

## Why

Today Claude Code sessions live in hand-named tmux windows and sessions. With several sessions open there is no way to know at a glance which one is working, which one is blocked waiting for a permission and which one finished and is waiting for the next instruction: you have to go in and look one by one. What is missing is **observable state** for each session, not a better window organizer.

## What Changes

- New panel in Emacs (`M-x claude-manager`) that lists in flat form all the Claude Code sessions launched from Emacs, sorted by attention: blocked on permission > finished its turn > working > waiting > dead.
- Each session shows name, tags, state and time since the last state change.
- The name is set automatically by Claude (generated title) and the user can change it; the manual name always wins.
- Tags are generated from the root of the project where the session was launched (plus the subfolder if different) and the user can edit them.
- Magit-style keybindings to create, open, rename, edit tags, kill, resume and refresh, with a help menu.
- Edited name and tags survive restarting Emacs; sessions whose process died can be resumed from the panel.
- Claude Code runs unmodified in a terminal inside Emacs, with the user's subscription; the global Claude Code configuration is not modified.

Out of scope for this change:
- Sessions launched outside Emacs (tmux or another terminal).
- Notifications (sound, desktop, messages) when a session changes state.
- Hierarchical grouping or collapsible sections.

## Capabilities

### New Capabilities
- `session-panel`: tracking of the life cycle and state of Claude Code sessions launched from Emacs, their identity (name and tags), their persistence and the panel that lists them and lets you operate them.

### Modified Capabilities
<!-- None: the project has no specs yet. -->

## Impact

- New code: this repository's Emacs Lisp package.
- Dependencies: `claude-code.el` (terminal and hook channel via `emacsclient`), a terminal backend (`eat` or `vterm`), `transient` for the menu, `project.el` (included in Emacs) for the project root, and the active Emacs server to receive the hooks.
- `claude` CLI: the `--session-id`, `--settings`, `--name` and `--resume` flags are used.
- Reading of an undocumented internal Claude Code format (`ai-title` entry in the transcript) for the automatic name; treated as best effort.
- A new local state file in the user's state directory.
