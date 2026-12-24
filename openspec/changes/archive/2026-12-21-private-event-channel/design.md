# Design

## Context

See proposal.md (Why). Today there are three uses of the Emacs server:

- Local hook: `emacsclient --no-wait --eval "(claude-manager-hook-receive ID B64)"`, detached and with `timeout 60`.
- Remote hook (`--nc`): the same `-eval` written by hand in the `server.el` protocol with `nc -U` over the socket that `ssh -R` forwards to `~/.cache/claude-manager/<id>-<nonce>.sock`.
- Keychain password: the remote launch script sends `-eval (claude-manager-remote-password "NONCE")` and reads the `-print` response with `sed`.

`claude-manager-ensure-server` starts `server-start` if needed. The registry stores neither the socket nor the `--settings`: both are generated on each launch or resume. `json-parse-string` of Emacs 31.1 rejects with `json-object-too-deep` from about 10000 levels (measured) and does not create symbols.

## Goals / Non-Goals

**Goals:**
- No process that can connect to the channel, local or remote, can execute code in Emacs.
- A single path for events and password, without `server.el` or `emacsclient`.
- Positive validation at the edge; impact of a false message bounded to panel states.

**Non-Goals:**
- Authenticating the sender within the user: a process of the same user (including the agent) can still send false events of a known session. A token per session does not help because the agent would read it from the same `--settings`.
- Changing the remote transport (`ssh -R`) or the remote socket directory.
- Compatibility with sessions launched by a previous version of the package.

## Decisions

### D1. Own listener with `make-network-process`
A `:family 'local :server t` server with `:filter` and `:sentinel`; each connection accumulates into its own text buffer (or a string in the process property). The filter only accumulates, checks the 16 KiB cap and, on seeing `\n`, queues the line with a 0 s timer and closes (or responds and closes on `password`).
Alternatives: keeping `server.el` and restricting functions (impossible: `server.el` always evaluates); TCP on localhost with a token (accessible to all users of the machine, requires bash `/dev/tcp`).

### D2. Single-line JSON, without an intermediate layer
`{"v":1,"op":"event","emacs_id":"<uuid>","event":{...}}` and `{"v":1,"op":"password","nonce":"<8hex>"}`; response to `password`: `{"password":"..."}` or `{"password":null}`. The script builds it with `jq -c` (one line, escapes resolved) and reads the response with `jq -r`.
Alternatives: sexps (`read` interns symbols, admits `#1=`, invites `eval`, hard to write in `sh`); ad hoc line with JSON in base64 (validatable with a regex, but two formats; the base64 only existed for the `-eval` of `server.el`).

### D3. Layered validation
1. Cap of 16 KiB (16384 UTF-8 bytes, counting the final `\n`) before parsing and a single line per connection.
2. `json-parse-string` (`:object-type 'hash-table`, `:null-object nil`, `:false-object :false`) inside `condition-case`. With hash tables the keys remain strings: with `'alist` Emacs 31.1 interns each key (measured), and a sender could make the obarray grow with invented keys.
3. Strict envelope: object; exact set of keys per operation; `v` = 1 (integer); `op` ∈ {event, password}.
4. `event`: `emacs_id` and `session_id` with an anchored UUID regex; `hook_event_name` ∈ list of events registered in `claude-manager-hooks`; optional ones (`notification_type`, `reason`, `transcript_path`, `tool_name`, `agent_id`) strings of 4096 characters at most, otherwise the event is discarded; extra keys ignored.
5. The result is the same plist that `claude-manager-events--parse` produces today, so that `claude-manager-events-apply` and what follows do not change.
Errors: always silence and close; never `display-warning` for external input (it keeps a sender from filling `*Warnings*`).

### D4. Limits
5 s deadline per connection (timer per connection, cancelled on close), cap of 32 open connections (the 33rd is closed immediately), one request per connection. Values in internal constants, not `defcustom`.

### D5. Single-use password
The nonce → password table with expiry is kept; reading removes the entry. The launch order does not change: the remote script requests the password and unlocks the keychain before running `claude`, so the nonce visible in `ps` is already consumed when the agent starts.

### D6. Local socket
Directory `$XDG_RUNTIME_DIR/claude-manager/` or, without that variable, `/tmp/claude-manager-<uid>/`. It is created with mode 0700; if it exists, owner = Emacs uid and a mode without group or other bits are required, otherwise it refuses to launch, naming the directory. Socket `<16 random hex>.sock`, `set-file-modes` 0600 after creating it. It is opened lazily from the dependency check of create/resume and closed (and deleted) in `kill-emacs-hook`. On each create/resume it is checked that the listener is still alive and the socket file exists (e.g. `/run/user/UID` deleted on logout with an Emacs daemon alive); if not, whatever remains is closed and a new socket is opened. When opening it, the `*.sock` files of the directory that refuse the connection are deleted (one non-blocking connection attempt per socket, with `:nowait`).

### D7. Hook script with a single mode
`claude-manager-hook EMACS-ID SOCKET JQ TIMEOUT NC`: validates the UUID, builds the message with `jq -c --arg id` and sends it with `timeout 60 nc -U` detached (stdio to `/dev/null`, in the background), always exiting with 0. `base64` and `emacsclient` stop being dependencies, locally and on the remote: the remote launch script reads the password with `jq -r` instead of `sed` + `base64 -d`, and the remote preflight stops requiring `base64`.

### D8. Local dependencies
The resolution of local programs replaces `emacsclient` and `base64` with `nc` and checks `-U` with the same test as the remote preflight (`nc -h` shows `-U`). Absolute path passed to the script, without a PATH search. The `-U` test is the only synchronous wait of the package: it runs only once per `nc` binary (path and modification date) with a 5 s cap and its result is stored; the function stays in the allowed list of the non-blocking test with its reason. Alternatives: asynchronous test inside an operation (changes the flow and the moment of the errors of a local create); test on load (the first create after startup could refuse).

### D9. Clean cut
`claude-manager-hook-receive`, `claude-manager-remote-password`, `claude-manager-ensure-server`, `claude-manager-hooks-socket` and the script's `emacsclient`/`--nc` modes are removed. No obsolete aliases.

## Risks / Trade-offs

- [The agent forges events of its session] → Impact bounded to state/order of the panel and title; `session_id` validated as a UUID; documented as an accepted risk.
- [Live sessions during a reload of the package lose events] → README: kill them with `k` and resume them with `R` (`R` rejects a live session). With Guix the update arrives on restarting Emacs, where all sessions die anyway.
- [New local `nc`] → Clear error before launching; the user's Guix package must add `netcat-openbsd`.
- [Variants of `nc` that do not close on receiving EOF from the server] → The server always closes after processing the line; `timeout 60` collects any hung case. Already tried in the current remote mode with `netcat-openbsd` and the macOS `nc`.
- [Deleting someone else's socket when cleaning up] → Only inside the own 0700 directory and only if the connection is refused. An accepted race remains: if another Emacs is between `bind` and `listen` when it is probed, its socket is deleted; that Emacs opens a new one at its next create/resume, and the sessions it already launched lose events until they are resumed. The window is microseconds.
- [Socket with permissions left open by the umask between create and `chmod`] → The 0700 directory already prevents access by other users in that interval.

## Migration Plan

No data migration: the registry does not change. After updating and restarting Emacs, creating or resuming generates the new `--settings`. Rollback: go back to the previous version of the package; the sessions launched with the new one will have to be resumed.
