# Proposal

## Why

The session buffers are named `*claude-manager:<place>*` with suffixes `<2>`, `<3>`…, so in `C-x b` or ibuffer you do not know what each one is on (today there are three indistinguishable `*claude-manager:mac:synapse-platform*`). The panel already shows an automatic name, but it only updates it by reading the transcript on each `Stop`, and the buffer never changes its name.

Claude Code already sends the title of the conversation as the terminal title, and eat receives it, over ssh too. It is a free, immediate source with no extra I/O that is ignored today.

## What Changes

- The terminal title Claude Code emits becomes a source of the generated title of the session, without the leading status glyph (`✳`, `◑`…). It arrives as soon as Claude Code emits it, without waiting for the `Stop`, in local and remote sessions.
- Reading the `ai-title` of the transcript is kept as a fallback (for example, for resumed sessions before the terminal emits a title).
- An empty title or one equal to the previous one changes nothing: the registry is not written, the panel is not redrawn and the buffer is not renamed.
- The session buffer follows the session name: `*claude-manager:<place>* <name>` when there is a manual name or a title; `*claude-manager:<place>*` when the name is only that of the directory. It is renamed when the name changes (new title, `r`, or removing the manual name). The name is truncated to a maximum length and without newlines.
- The manual name still always wins.
- Out of scope: regenerating the name with Claude (`claude -p`) when the conversation changes topic. The Claude Code title is set at the start of the conversation and this change does not refresh it; it remains a possible future change on top of this one.

## Capabilities

### New Capabilities

(none)

### Modified Capabilities

- `session-terminal`: the requirement "Name of a session buffer" now includes the session name and follows it when it changes.
- `session-panel`: the requirement "Automatic name with priority for the manual name" now also takes the title from the terminal title, updated while the session is alive.

## Impact

- `claude-manager-host.el`: new generic function to receive the title changes of a session's terminal.
- `claude-manager-host-eat.el`: implementation with eat's `set-title-function`; initial buffer name.
- `claude-manager-core.el`: apply the received title (same path as `--apply-transcript`), rename the buffer when the effective name changes, also from `claude-manager-rename`.
- `claude-manager-naming.el`: title cleanup (glyph, spaces, newlines, length) and buffer name.
- Tests: fake terminal that emits titles, without network or `claude`. README and screenshot of `C-x b`/ibuffer for the PR.
- No new dependencies; no changes to the registry (the `:title` field is already persisted).
