# Proposal

## Why

The test `claude-manager-remote-sessions-never-open-a-tramp-connection` (T84) failed in 1 of 7 CI runs with `(error "Invalid base64 data")`, without any related change. The cause is in the test infrastructure, not in the package: the ssh stub (`test/bin/ssh-stub`) appends each call to a single shared log, and `claude-manager-remote-test-calls` reads and decodes it while other stubs are still writing.

The write is not atomic. I measured it with `strace` on a 30 KB block:
- with bash (Guix's `/bin/sh`) the `printf` comes out in chunks of 4096 bytes;
- with dash (Ubuntu's `/bin/sh`) it comes out in two `write`s: the block and then the newline.

There are two possible failures:
- the reader sees half a line;
- two concurrent stubs interleave their blocks, and the corruption stays permanently in the log.

The launch calls carry large arguments (the hook script embedded in `--settings`), so the risk is real in all the remote tests that read the log (18 uses).

A flaky test blocks merges, because `test (31.1)` is mandatory on `dev` and `main`.

## What Changes

- The stub writes each record (a call, or the exit of a call) into its own file inside a log directory. It first writes a temporary one and then does `mv` in the same directory, which is atomic. So no reader sees half a record and two writers never share a file.
- `claude-manager-remote-test-calls` reads that directory and returns the calls in the same format and order as today.
- The other uses of the log are adapted:
  - the preflight recognizes the stub processes by `SSH_STUB_LOG` in their environment;
  - the password test searches for the password in the log, and now searches for it in the files of the directory.
- A new stress test reproduces the corruption before the fix.

## Capabilities

### New Capabilities

None.

### Modified Capabilities

None. Only the test infrastructure and the stub change; `skip_specs: true` is declared.

## Impact

- `test/bin/ssh-stub`.
- `test/claude-manager-remote-test-helper.el`: log variable and parser.
- `test/claude-manager-ssh-stub-test.el` (T10 and the password search) and `test/claude-manager-remote-preflight-test.el`, if they need adjustments.
- No change to the package code.
