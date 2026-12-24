# Proposal

## Why

The events of the channel carry the path of the transcript, and Emacs opens it at the end of each turn without checking what it is. Any process of the user that knows the session's identifier, the agent included, can send one. Reproduced on 2026-12-24 by calling the reader directly: with a FIFO, Emacs hangs until it is killed; a `/ssh:host:...` name reaches the file name handlers, which for TRAMP means a synchronous connection. Both break the rule that receiving events never blocks Emacs.

## What Changes

- A path that is not absolute or does not end in `.jsonl` is ignored. The rest of the event is applied.
- Emacs only reads local transcripts that are regular files, and never interprets the path as a remote or otherwise special file name.

## Capabilities

### New Capabilities

None.

### Modified Capabilities

- `event-channel`: which transcript paths are accepted from an event and what may be opened because of one.

## Impact

- `claude-manager-events.el`: validation when decoding.
- `claude-manager-naming.el`: the read of the local transcript.
- `README.md`: the channel security section.
