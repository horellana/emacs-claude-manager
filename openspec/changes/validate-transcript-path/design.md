# Design

## Context

`claude-manager-events-decode` only limits the path to 4096 characters. After `Stop` or `StopFailure`, a timer calls `claude-manager-naming-read-transcript`, which uses `file-attributes` and `insert-file-contents-literally`. `ignore-errors` contains errors, but not a wait. For a remote session the path goes, quoted, to a `tail` over ssh, asynchronous and limited to 15 seconds.

## Goals / Non-Goals

**Goals:** no path received through the channel can block Emacs or open a connection from it.

**Non-Goals:**
- Preventing a process of the user from choosing which `.jsonl` file is read: it can already read those files, and only the title and the usage come out.
- Changing the remote read, which cannot block Emacs.

## Decisions

1. **Check the shape when decoding: `/....jsonl` on one line.** It is a positive rule that holds for local and remote sessions.
   - Rejected: requiring the path to be under `~/.claude/projects`. `CLAUDE_CONFIG_DIR` moves it, also on a remote host whose value Emacs does not know.
   - Rejected: requiring the file name to be the `session_id`. It is an internal detail of Claude Code, and if it changed titles would silently stop updating.
2. **An unusable path is dropped, not the event.** The state is the important part; the title is best effort. Discarding the event would freeze the row if Claude Code changed the file name.
3. **Read with `file-name-handler-alist` bound to nil, and only if `file-regular-p`.** Without handlers a `/ssh:` name is just a local file that does not exist, and the same goes for any other special name (archives, compression). It goes in the reader, not in the decoder, because the file system must be checked just before opening, and so that every caller is covered.
   - The size is taken from the target of a symbolic link. Today it is that of the link itself, so only its first few bytes are read and the title is lost.
   - Rejected: discarding names with `file-remote-p`, which does not cover the other handlers.

## Risks / Trade-offs

- [The file could be swapped for a FIFO between the check and the read] → Accepted: it takes a process of the same user winning a race, and it can already disturb this Emacs in simpler ways.
- [A regular file on a hung network mount still blocks] → Accepted: it is the same for any file the user opens.
