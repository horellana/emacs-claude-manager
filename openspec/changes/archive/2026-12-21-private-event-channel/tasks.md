# Tasks

## 1. Protocol and validation (pure functions)

- [x] 1.1 Add the decoding of a channel line: 16 KiB cap, `json-parse-string` in `condition-case`, strict envelope per operation (`v` = 1, `op` ∈ {event, password}, exact keys) and, for `event`, UUID in `emacs_id` and `session_id`, `hook_event_name` in the registered list, optional ones as strings of 4096 characters at most and extra keys ignored; it returns the same event plist as today or nil (D2, D3). Verified with unit tests of the event-channel scenarios "Unknown version", "Unknown field in the envelope", "Invalid JSON or extreme nesting", "Extra field inside the event", "Invalid conversation identifier" and "Unknown event name", and that a Lisp form in a text field is returned as text without being evaluated.

## 2. Local listener

- [x] 2.1 Add the listener module: private directory (create 0700 or require owner and mode), random 0600 socket, lazy opening, closing and deletion in `kill-emacs-hook`, cleanup of sockets that refuse the connection (D6). Verified with batch tests with a real socket of the scenarios "Directory owned by someone else", "Two Emacs instances" (two listeners in the same directory), "Leftovers of an Emacs that ended badly" and "Exiting Emacs", and by checking the modes of directory and socket.
- [x] 2.2 Reception per connection: accumulate, cut at `\n`, one request per connection, 5 s deadline, cap of 32 connections, silent close of what is invalid and deferred application of the event with a timer (D1, D4). Verified with tests with a real socket and fake clock of "A message with Lisp code" (`(kill-emacs)` is not evaluated), "Line too long", "Fragmented message", "Valid event", "Event from an unknown session", "Connection that does not finish its line" and "Many connections at once".
- [x] 2.3 `password` operation: answer `{"password":…}` or `{"password":null}` and forget the nonce on reading it (D5). Verified with tests of "First request for a nonce" and "Second request for the same nonce", and of an expired nonce.

## 3. Hook script and dependencies

- [x] 3.1 Rewrite `bin/claude-manager-hook` with a single mode (`EMACS-ID SOCKET JQ TIMEOUT NC`): message with `jq -c`, detached send with `timeout 60 nc -U`, exit always 0 (D7). Verified with the script tests against a real listener: the event arrives, and with absent programs, nonexistent socket or busy Emacs the script ends instantly with 0 and without output.
- [x] 3.2 Resolve the local `nc` and check `-U` in the dependency check of create and resume, stop requiring `emacsclient` and `base64`, and generate the `--settings` with the path of the own socket (D8). Verified with tests of the session-panel scenarios "Resume without dependencies", "Local nc without Unix socket support" and "Without emacsclient" (the Emacs server is still not started), and of "A session does not receive the address of the Emacs server".

## 4. Remote sessions

- [x] 4.1 Forward the own socket with `ssh -R`, request the password with the `password` message and read it with `jq -r`, and remove `base64` from the remote preflight (D5, D7). Verified with the tests of the ssh stub and of remote-core: remote events arrive ("Claude finishes its turn on the remote", "Two sessions on the same host", "Channel from a previous run"), the keychain is unlocked with the password only once, and "A process on the host tries to execute code in Emacs" (`server.el` protocol through the forwarded channel: nothing is evaluated).

## 5. Clean cut and documentation

- [x] 5.1 Remove `claude-manager-hook-receive`, `claude-manager-remote-password`, `claude-manager-ensure-server`, `claude-manager-hooks-socket` and the script's `emacsclient` and `--nc` modes, and adapt the tests and helpers that used them (D9). Verified with `grep` with no results in the code and with `nice -n 20 make test`, `nice -n 20 make compile lint` green.
- [x] 5.2 Update the README: security section (the channel evaluates nothing; remaining risk: false events from a process of the same user), dependencies (`nc` with `-U`, without `emacsclient`), "How it works", the `server.el` dependency removed from the limitations and the note about resuming live sessions after updating. Verified by reviewing the diff.

## 6. Integrated verification

- [x] 6.1 Manual test in a separate Emacs, with its own registry and `netcat-openbsd` available, of a local session and a remote one on `mac`: the states update, the keychain is unlocked, `server-running-p` is still nil, and sending `(kill-emacs)` or a line of the `server.el` protocol to the local socket and to the forwarded one has no effect. Verified by writing down the result in this task.
  - Result (2026-12-21, isolated Emacs in tmux with its own registry and `XDG_RUNTIME_DIR`): the channel opens with the first session (0600 socket in a 0700 directory). The local session moved to TRABAJANDO (`Bash` tool) and to TERMINÓ, and the remote one on `mac` did the same, with events arriving through the channel. `ssh -R` forwards the channel socket. `server-running-p` and `server-process` stayed nil. `(kill-emacs)`, `(setq …)`, lines of the `server.el` protocol and a valid event with Lisp in `reason`, sent to the local socket and to the one forwarded from the Mac, were not evaluated and Emacs kept responding; an unknown nonce received `{"password":null}`. The hash of `~/.claude/settings.json` did not change. The keychain unlock was not exercised: the Mac's keychain was already open and was not locked so as not to affect another live remote session; it remains covered by the automatic tests with the stub.

## Workflow follow-up

- Add `netcat-openbsd` to the user's Guix package before updating it.
- Archive the change after the review and sync the specs.
