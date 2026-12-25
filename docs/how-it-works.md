# How it works

When each session is launched, `claude` is given a `--settings` with hooks specific
to that session. Each hook runs `bin/claude-manager-hook`, which trims the payload
with `jq -c` down to a one-line JSON message and sends it with
`timeout 60 nc -U SOCKET` to this Emacs's event channel. The send runs detached and
does not wait for a response, so Claude never waits for Emacs. The channel
validates the line, queues it, and the work is deferred with timers, so receiving
events does not block Emacs. The state is deduced from those events and from the
death of the process, not from interpreting the text of the terminal.

The list of background tasks of a payload is not sent: the script sends two integers,
`pending_agents` (subagents and workflows) and `pending_tasks` (the rest), so the commands and
descriptions of the tasks do not reach Emacs. The script prints nothing, so answering a
permission or a form of an MCP server stays with you. The fields are listed in
[Hook fields](development.md#hook-fields).

The one exception is the status mark of the terminal title. No hook runs when a
permission dialog is approved (the next one comes after the tool), so a change
from `✳` to a working mark (`◐`, `◑`, `◒`, `◓`) moves a session in `PERMISSION`
to `WORKING`. Any other mark, or a title without one, changes nothing. Emacs also
remembers who is asking, the main conversation or a subagent, so that the events
of the others do not clear the warning. A form of an MCP server does not say who opened
it, so it is remembered apart, and only its own answer clears it. In `PERMISSION`,
while the last mark is `✳` the dialog is still open, and no start or end of a tool,
nor answer to a form, clears it, whoever it comes from. Without a mark, those events
clear the warning of their own conversation, so one tool that ends can hide the dialog
of another (see [States](usage.md#states)).

The absolute paths of `jq`, `timeout` and `nc` that Emacs found are passed to the
script, which uses exactly those binaries even if Claude's `PATH` is different. If
one of those paths disappears later (for example, with `guix gc` of a path that is
not in a profile), that session stops updating: the script does not fall back to
`PATH`.

The time column updates every second while the panel is visible, also when you show
it with `C-x b`.

Your `~/.claude/settings.json` is never modified. Since the hooks travel only in the
sessions launched by the package, sessions from other terminals do not even call
Emacs, and they do not appear in the panel either.

## Event channel security

Events arrive through a Unix socket specific to this Emacs, not through the Emacs
server (`server.el`), which is no longer started or needed:

- The socket lives in `$XDG_RUNTIME_DIR/claude-manager/<16 hex>.sock` (or in
  `/tmp/claude-manager-<uid>/` if there is no `XDG_RUNTIME_DIR`). The directory is
  0700, the socket 0600, and the name is random per Emacs instance. It is opened
  when the first session is created and closed when Emacs exits.
- It only accepts one-line JSON messages (version 1, capped at 16 KiB including the
  newline) and **never evaluates** what it receives. Anything that does not follow
  the format is silently discarded. The `session_id` is validated as a UUID before
  it is saved.
- The transcript path of an event is used only if it is absolute, has a single line
  and ends in `.jsonl`; otherwise the path is ignored and the rest of the event
  applies. Emacs opens a local transcript only if it is a regular file (symbolic
  links are followed), and never treats the path as a remote file name.
- The context window size of an event is used only if it is an integer between 1
  and 100,000,000; otherwise it is ignored and the rest of the event applies.
- Each number of pending background work is used only if it is an integer between 0
  and 10,000; otherwise it counts as absent and the rest of the event applies.
- It only receives: it never sends anything to whoever connects to it, so no secret
  can be asked from it.

The macOS keychain password does not use this channel. Emacs types it in the
terminal of the session when `security unlock-keychain` asks for it (see
[macOS keychain](remote-sessions.md#macos-keychain)). It types it at most once, only
within 30 seconds of the launch, and forgets it if you type in that terminal first.
`claude` starts after the keychain is unlocked, when Emacs no longer has a password
to type, so it cannot get it by writing the same request in the terminal.

Accepted risk: any process of your own user, including the agent itself (it sees
the socket path in its `--settings`), can send fake events for a session whose
identifier it knows. They can change what the panel shows (state, order, title and
other columns) and also the conversation that `R` resumes, by sending another valid
UUID: the conversation of a session legitimately changes with `/clear`, `/branch`
or `/background`, so the channel cannot tell a fake event from a real one. If that
other conversation is running in the background and
`claude-manager-resume-stop-running` is `t`, `R` stops it without asking. A fake
event does not execute code.
