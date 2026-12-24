# CLAUDE.md

Emacs package that lists and manages Claude Code sessions launched from Emacs (in its own `eat` terminal), sorted by how much they need the user's attention.

## Branches

- Integration branch: dev
- Production branch: main

## Planning

- Work is planned with OpenSpec (`openspec/`). Before implementing, check the active change in `openspec/changes/`.
- Everything in the repository is written in English: OpenSpec artifacts, documentation, code comments, commits, and PR titles and descriptions. Do not add new Spanish text; the archived changes keep the old Spanish UI labels as quotes.

## Project constraints

- Never modify the global Claude Code configuration (`~/.claude/settings.json`). Hooks are injected per session with `claude --settings`.
- Only sessions launched from Emacs are managed. Sessions in tmux or other terminals are out of scope.
- `claude` must run unmodified, with the user's authentication (subscription). Do not use the Agent SDK or API keys.
- Receiving hook events must never block Emacs: the handler only updates the state and defers the work with timers.
- The transcript's `ai-title` entry is an internal Claude Code format: read it only as best effort and with a fallback value.
