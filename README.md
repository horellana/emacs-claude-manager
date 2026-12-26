# claude-manager

A magit-style panel that lists the Claude Code sessions launched from Emacs,
sorted by how much they need your attention. With several sessions open, you see
at a glance which one is waiting for a permission, which one finished and which
one is still working.

Claude Code runs unmodified in a terminal inside Emacs (with `eat`), under your
own account. It can also run on another host over SSH (see
[Remote sessions](docs/remote-sessions.md)).

![Panel with sessions in different states](docs/screenshots/panel.png)

## Why this package

This package shows Claude Code's own interface in `eat`, and one panel that sorts
the sessions by urgency. Local sessions and sessions on other hosts over SSH are
in the same panel, and no TRAMP connection is opened for them. It works with
Claude Code only, and it has no IDE integration: no diffs, selection tracking or
MCP tools.

There are other ways to run several agents, in Emacs and out of it. This is what
their documentation said on 2026-12-24:

- [`claude agents`](https://code.claude.com/docs/en/agent-view), the agent view of
  Claude Code itself, lists background sessions in a terminal, grouped by state
  with those that need you at the top. They keep running with the terminal closed,
  and by default each one moves to its own git worktree before editing. It is in
  research preview, its sessions are local, and those open in other terminals
  appear only once you send them to the background. **It is the better choice** if
  you do not live in Emacs, or want sessions that go on after closing it.
- [Magnus](https://github.com/hrishikeshs/magnus) is the closest to this package: a
  Magit-inspired buffer for several Claude Code and Codex agents, each in a `vterm`
  buffer. `a` visits the next agent waiting for you, safe operations can be
  approved automatically, and the agents coordinate through a shared file in the
  project. It does not mention remote hosts. It needs Emacs 28.1 or later. It
  recommends Codex, and Anthropic models released after Claude Opus 4.6 "are
  deprecated for use with Magnus". **It is the better choice** if you use Codex too,
  or want the agents to work together.
- [agent-shell](https://github.com/xenodium/agent-shell) talks to agents through
  ACP and draws its own buffer, with "no terminal emulation". "Works with 26
  agents today". The overview table and the mode-line attention come from
  separate add-ons (`agent-shell-manager`, `agent-shell-attention.el`). It starts
  the agent on the remote host when the directory is a TRAMP one. **It is the
  better choice** if you use agents other than Claude Code, or prefer a native
  Emacs buffer to a terminal.
- [claude-code.el](https://github.com/stevemolitor/claude-code.el) runs the
  Claude CLI in a terminal buffer (`eat`, `vterm` or `ghostel`), with several
  instances that you switch with a selection command, and notifies you when
  Claude finishes. It needs Emacs 30.0 or later. **It is the better choice** if
  you want to pick the terminal or want that notification.
- [claude-code-ide.el](https://github.com/manzaltu/claude-code-ide.el) runs the
  CLI in a terminal buffer (`vterm`, `eat` or `ghostel`), lists instances across
  projects and adds IDE integration through MCP: ediff diffs, selection tracking
  and Emacs tools. It needs Emacs 28.1 or later. **It is the better choice** if
  you want Claude to work with your editor.

## Requirements

- Emacs 30.1 or later.
- `eat` (the terminal `claude` runs in) and `transient` (the `?` menu). No other
  Emacs package is needed.
- `jq`, `timeout` and `nc` with Unix socket support (`-U`, for example
  `netcat-openbsd`), used by the hook script. A GNU netcat without `-U` does not
  work. `emacsclient` and `base64` are no longer needed.
- The `claude` CLI, logged in with your own account. It works with the
  subscription; no API key is needed.

For remote sessions, the requirements of the remote host are in
[Remote sessions](docs/remote-sessions.md); `ssh` (`claude-manager-ssh-program`) is
local.

Before creating or resuming a local session, the package checks that `claude`,
`jq`, `timeout` and `nc` (with `-U`) are in `exec-path`. If any is missing, the
action is rejected with an error that names the missing ones and nothing is
launched. Whether `nc` supports `-U` (`-u`, UDP, does not count) is checked in the
background the first time, while the row shows `STARTING` or `RESUMING` (see
[Operations in progress](docs/usage.md#operations-in-progress)).

## Installation

### With Guix

For development, or to try it without installing anything, the repository's
`manifest.scm` brings together Emacs, `eat`, `transient`, `jq`, `git`,
`coreutils` (`timeout`) and `netcat-openbsd` (`nc -U`). It also includes
`openssh`, which only the remote session tests use:

```sh
guix shell -m manifest.scm
```

Inside that environment, load the package from the repository:

```sh
emacs -Q -L . --eval "(require 'claude-manager)"
```

### With `package-vc-install`

`eat` and `transient` are installed automatically as dependencies (they come from
NonGNU ELPA and ELPA):

```elisp
(package-vc-install "https://github.com/horellana/emacs-claude-manager")
```

Then:

```elisp
(require 'claude-manager)
```

## First steps

1. `M-x claude-manager` opens the panel (`*claude-manager*`).

   ![Empty panel naming the keys to start](docs/screenshots/empty-panel.png)

2. Press `c` and choose a directory to create a session. A directory such as
   `/ssh:host:/path` starts it on that host (see
   [Remote sessions](docs/remote-sessions.md)).
3. `RET` opens the session buffer, where you talk to Claude Code as in a
   terminal.
4. Back in the panel, the rows that need you are at the top: first `PERMISSION`,
   then `DONE`. `a` in the panel, or `M-x claude-manager-next-waiting` from any
   buffer, goes to the next one (see
   [Next session that needs you](docs/usage.md#next-session-that-needs-you)).

To see in the mode line how many sessions need you, even with the panel closed,
add `(claude-manager-mode-line-mode 1)` to your configuration (see
[Mode-line indicator](docs/usage.md#mode-line-indicator)):

![Mode line with three sessions waiting and one finished](docs/screenshots/mode-line.png)

`?` opens the command menu:

![Panel command menu](docs/screenshots/dispatch.png)

The screenshots use sample sessions; regenerate them with
`docs/screenshots/render.el` (see the comment at the top of the file).

## Documentation

- [Usage](docs/usage.md): keys, states, columns, colors, the mode-line
  indicator, names, resuming and options.
- [Remote sessions](docs/remote-sessions.md): requirements of the remote host,
  connection loss and security.
- [How it works](docs/how-it-works.md): hooks and the security of the event
  channel.
- [Upgrading](docs/upgrading.md): what to do with sessions and configuration from
  an earlier version.
- [Development](docs/development.md): tests, hook fields, benchmarks, CI and the
  manual test.

## Limitations

- Only sessions launched from Emacs with this package are shown (not tmux or other
  terminals). Remote sessions also have their own limitations (see
  [Remote sessions](docs/remote-sessions.md)).
- The automatic title depends on internal, undocumented Claude Code formats (the
  terminal title and the transcript's `ai-title` entry). It is best effort: if they
  fail, the name of the folder is used. The title is set at the beginning of the
  conversation and does not follow topic changes; use `r`.
- Recognizing a `/fork` fork or an agent launched from the agent view depends on an
  internal Claude Code file. If the field for forks or one of the two for agents
  changes, those events may change the row again. If both agent fields changed at
  once, the row could stop updating after `←`; this is fixed by killing the session
  with `k` and resuming it with `R`.
- Sessions launched before upgrading do not report state until they are killed with
  `k` and resumed with `R` (see
  [Upgrading from an earlier version](docs/upgrading.md)).
- An event that waits more than 60 s for a busy Emacs to handle it is lost. The next
  event corrects the state.
- Two events very close together can arrive out of order, because each one travels in
  its own detached `nc`. For example, a late `PostToolUse` after `Stop` would leave
  the row in `WORKING` until the next event.
- After `/clear`, if Emacs dies before the next prompt, `R` resumes the previous
  conversation.
- There are no notifications (sound, desktop) when a session changes state.
- Several Emacs sharing the same registry are not supported: the last one to write
  wins.

## License

Copyright (C) 2026 Hector Orellana

claude-manager is free software: you can redistribute it and/or modify it under the terms
of the GNU General Public License, version 3 or (at your option) any later version. See
[LICENSE](LICENSE).

`bench/pgtk-damage.patch` is a patch to GNU Emacs and keeps the license of Emacs (GPL 3 or
later).
