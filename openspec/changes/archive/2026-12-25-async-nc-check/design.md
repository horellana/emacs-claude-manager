# Design

## Context

`claude-manager-hooks-programs` finds the four programs and then calls `claude-manager-hooks--nc-unix-p`, which runs `nc -h` with `call-process` under `timeout 5` and caches definite answers by path and modification time. Creating a local session is synchronous and returns an IDLE session; resuming one is already an operation (`claude-manager-op`), and so is creating a remote one, with a provisional row.

## Goals / Non-Goals

**Goals:** no synchronous wait in the package; the same errors and the same cache rules, except for decision 8.

**Non-Goals:** removing the `timeout` dependency; changing the hook script or the remote preflight; checking `nc` when the package loads.

## Decisions

1. **`claude-manager-hooks-programs` never starts a process.** It signals at once for missing programs and for an `nc` whose cached answer is "no". An unknown answer is not an error there.
2. **The process belongs to `core`.** `hooks` keeps only the cache and its interpretation: `claude-manager-hooks-nc-status PROGRAMS` returns `ok`, `bad` or `unknown`, and `claude-manager-hooks-nc-record NC MTIME EXIT OUTPUT` stores a definite answer and returns non-nil if the binary is usable. MTIME is read before the process starts, so a binary replaced meanwhile is asked again. `core` runs `nc -h` with `claude-manager-core--run-local-async`, capped at 5 s (`claude-manager-core--nc-timeout`) by an Emacs timer instead of `timeout`.
   - Rejected: running it from `hooks`, because the asynchronous runners live in modules that require it.
3. **One step, `claude-manager-core--op-check-nc OP PROGRAMS THEN`.** With `ok` it calls THEN at once, in the same call; with `unknown` it runs the check as the process of OP, so cancelling OP ends it; an unusable `nc` signals the error of today as a step of OP.
4. **Creating a local session becomes an operation of type `create`,** like a remote one: registered as dead and provisional, saved only when launched, removed on failure. With a known `nc` every step runs inside `claude-manager-create`, which returns an IDLE session, calls CALLBACK before returning and signals launch errors, as today. With an unknown one it returns the provisional session and the end arrives through CALLBACK.
   - Rejected: always deferring, which would change the common case for no gain.
5. **Resuming checks `nc` before anything else,** so an unusable one never leads to stopping a background session. The programs are resolved and checked again just before launching, as today, because a confirmation may take minutes; normally that answer is cached.
6. **What counts as an answer does not change.** The standard error of `nc -h` is read too, because OpenBSD's prints its help there. Exit 0, or output with any exit, is definite and cached. A check that ran out of time, was killed by a signal or failed without output refuses the operation and is not cached.
7. **A failed save of the registry after launching only warns.** Claude is already running, so the creation ends `ok` and the row stays.
8. **`-U` is matched with its case.** The current search follows `case-fold-search`, so the help of an `nc` that only has `-u` (UDP) passes. The requirement already asks for Unix sockets; the remote preflight already tells them apart.

## Risks / Trade-offs

- [`claude-manager-create` returns a session that is not IDLE yet the first time] → The commands ignore the return value, remote sessions already behave this way, and the docstring says it.
- [Two sessions created at once may both run `nc -h`] → Harmless: the answer is the same and it is cached once.
