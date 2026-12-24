# Tasks

## 1. Path of the event

- [x] 1.1 Validate the shape of `transcript_path` when decoding in `claude-manager-events.el` (decisions 1 and 2). Verify with tests that relative paths, other extensions and paths with a newline leave the event without a path but applied, that valid ones (also non-ASCII) are kept, and that a value that is not text or is too long still discards the event.

## 2. Local read

- [x] 2.1 Make the read in `claude-manager-naming.el` ignore file name handlers and accept only regular files (decision 3). Verify with tests that a FIFO returns without waiting (under a hard timeout, in a child process), that no handler is called for a `/ssh:` name, that a symbolic link to a transcript is read, and that the session keeps its title when nothing can be read.
- [x] 2.2 State in the channel security section of `README.md` which paths are accepted. Verify that the text matches the behavior.

## 3. Verification

- [x] 3.1 Run `nice -n 20 make compile`, `lint` and `test` inside `guix shell --pure -m manifest.scm` and verify that they pass.
