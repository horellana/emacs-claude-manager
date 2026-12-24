# Proposal

## Why

Claude Code can now move a conversation to a **background session** (`claude --bg`, `claude agents`, `claude attach`, `claude stop`). That session is run by a `claude bg-spare …` process of the Claude Code daemon, whose command line carries neither `--resume <id>` nor `--session-id <id>`. That is why the current check does not see it: on resuming from the panel, `claude --resume <id>` is launched, which ends with code 1 and the message "That session is running in the background (51fa75a2)…". The user is left with a dead terminal and no explanation in Emacs. It happened on 2026-12-15 with a remote session in `mac:synapse-platform`.

In addition, the manual test of 2026-12-23 (Claude Code 2.1.357) showed that `/background` does not keep the id: it creates a new conversation, the **copy**, with another `sessionId`. Searching only for the id the panel saves does not find it, and on resume the old conversation is reopened, without what was done in the background, while the copy is still alive.

## What Changes

- On resume, the continuation of the conversation is followed: if the transcript ends with a `continued-in` entry, the conversation that counts is the copy it points to. It is searched for in the background and that one is resumed, and the panel saves its id. If the copy has no turns, the previous one is resumed, because Claude Code cannot resume an empty conversation.

- Before resuming a MUERTA (dead) session, local or remote, `claude agents --json` is consulted on the machine where the session runs. If there is a background session (`kind: "background"`) with the `sessionId` of the conversation or of its continuation, the conversation is still active.
- In that case the user is asked whether to stop the background session and resume it here. The question names its short id.
  - If they answer no, a `user-error` comes up saying that the conversation is still in the background and how to open it (`claude attach <id>`), and nothing is launched.
  - If they answer yes, `claude stop <id>` is run, it waits for the session to stop appearing in the list and then `--resume` is launched. If it does not stop in time, a `user-error` comes up and nothing is launched.
- Remotely, the query goes in the same `ssh` of the preflight that already exists, without adding connections. The stop uses a second synchronous `ssh` with a limit, like that of the orphan process.
- If the installed `claude` has no `agents` or the query fails, the current behavior is kept.
- A new option, `claude-manager-resume-stop-running`, decides what to do on resume when the conversation is still running, both in a background session (local or remote) and in a remote orphan process: `ask` (default) asks, `t` stops it without asking and `nil` never stops it (same message as when declining the question, without launching anything).

## Capabilities

### New Capabilities

None.

### Modified Capabilities

- `remote-sessions`: a Claude Code background session on the host also counts as a live conversation and stopping it is offered before resuming. In addition, "Resume a remote session" (the orphan process) now depends on the option `claude-manager-resume-stop-running`.
- `session-panel`: on local resume the same rule applies: `--resume` is not launched while the conversation is still in a background session without first offering to stop it. The option `claude-manager-resume-stop-running` is added.

## Impact

- `claude-manager-remote.el`: the preflight script lists the background sessions; the preflight plist gains `:background`.
- `claude-manager-core.el`: `claude-manager-resume` and `claude-manager-core--resume-remote` ask and stop the session before launching. There is a new local query, synchronous and with a limit.
- `claude-manager-core.el` defines the option `claude-manager-resume-stop-running` and applies it to the background session and to the remote orphan. `README.md` documents it.
- External dependency: the Claude Code subcommands `claude agents --json` and `claude stop <id>`, which are an internal interface and may change. They are read as best effort.
- `claude-manager-naming.el` or `claude-manager-core.el`: local reading of the continuation. Remotely it is done by the preflight script and the stop one, without new connections.
- Internal format: the transcript's `continued-in` entry is read as best effort, the same as `ai-title`. If it is missing or not understood, the saved id is used, as until now.
- Tests: remote preflight (`claude` stub), local and remote core, and the stop script.
