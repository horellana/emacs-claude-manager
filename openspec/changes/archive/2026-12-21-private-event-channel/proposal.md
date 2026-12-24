# Proposal

## Why

Today the hook events reach Emacs through the `server.el` socket, which evaluates any Lisp it receives. In remote sessions `ssh -R` forwards that socket to the host, so any process of the user there, including the agent itself (which sees the socket path in its `--settings`), can execute arbitrary code in the local Emacs. The same holds locally for each `claude`. Besides, the remote channel depends on the internal protocol of `server.el`.

## What Changes

- Emacs opens its own event channel: a Unix socket served with `make-network-process` that only understands single-line JSON messages and **never evaluates** what it receives.
- Versioned protocol with two operations: `event` (no response) and `password` (answers once per nonce with the password of the remote keychain). Positive validation: strict envelope (unknown key = message discarded), extra keys inside `event` ignored, identifiers in UUID or hexadecimal format, `hook_event_name` from a known list, maximum length per line.
- Channel limits: one request per connection, deadline for receiving the line, cap on open connections; what is invalid is closed in silence. The filter only queues; the work is deferred with timers.
- Life cycle of the local socket: private directory (0700, verified owner), 0600 socket, random name per Emacs instance, lazy startup, closing when Emacs exits and cleanup of abandoned sockets.
- Local and remote sessions use the same channel; `ssh -R` forwards the own socket instead of the `server.el` one.
- The hook script always sends with `nc -U`; `nc` with Unix socket support becomes mandatory locally too and is checked before launching or resuming.
- **BREAKING**: the path through `server.el` is removed: `claude-manager-hook-receive`, `claude-manager-remote-password`, `claude-manager-ensure-server` (the package no longer starts the Emacs server) and the script's `emacsclient` mode. `emacsclient` stops being a dependency. No transition version: a session still alive while the package is reloaded stops updating its state until it is resumed.
- The `session_id` of an event is validated as a UUID before storing it, so that a false event does not change the conversation that `R` resumes.

## Capabilities

### New Capabilities
- `event-channel`: private channel through which sessions send events and request data from Emacs: protocol, validation, guarantee of not evaluating, limits, password response and socket life cycle.

### Modified Capabilities
- `session-panel`: "Dependencies checked before launching" now requires `nc` with Unix sockets instead of `emacsclient`.
- `remote-sessions`: "Remote session events" stops exposing the Emacs server on the host: what is forwarded only accepts the protocol of the own channel.

## Impact

- Code: `claude-manager-events.el` (reception and validation), `claude-manager-hooks.el` (socket, dependencies, `--settings`), `claude-manager-core.el` (local and remote launch, password, removal of `ensure-server`), `claude-manager-remote.el` (password), `bin/claude-manager-hook` (a single mode with `nc -U` and JSON), and a new module for the listener.
- Tests: those of the hook script, the pipeline, the remote sessions and the ssh stub that today speak the `server.el` protocol.
- Dependencies: `nc` with `-U` (e.g. `netcat-openbsd`) locally; the user's Guix package must include it. `emacsclient` stops being used.
- Documentation: security section, dependencies and "How it works" in the README.
