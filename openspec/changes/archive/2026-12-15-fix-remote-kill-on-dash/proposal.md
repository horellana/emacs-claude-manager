# Proposal

## Why

When resuming a remote session whose conversation is still alive on the host, `claude-manager-core--end-orphan` ends the group of the orphaned process with `kill -TERM -- -PGID` and checks that it ended with `kill -0 -- -PGID`, run with `/bin/sh`. On Debian and Ubuntu `/bin/sh` is dash, and its `kill` rejects `--` before a negative PID ("Illegal number"). Both commands fail, the script exits with 0 and the system reports that it ended the process. That way a second `claude` is launched on the same conversation, which is exactly what the requirement "Resume a remote session" of `remote-sessions` forbids.

The first CI run (PR #19, Ubuntu runner) detected it: T100 and T101 of `test/claude-manager-remote-core-test.el` fail. It does not show up locally because on Guix `/bin/sh` is bash, and on macOS `/bin/sh` is not dash either.

## What Changes

- `claude-manager-core--end-orphan` uses `kill -TERM -PGID` and `kill -0 -PGID`, without `--`. That form works in dash and in bash (I checked it with both), and it is the one already used by the watchdog of the remote launch (`kill -HUP -$g`, `kill -KILL -$g`).
- The script is generated in a pure function, so that it can be tested with dash and with bash without depending on the machine's `/bin/sh`.
- `manifest.scm` adds `dash`, so that the test also runs locally.

## Capabilities

### New Capabilities

None.

### Modified Capabilities

None. The requirement "Resume a remote session" already demands this behavior; the change fixes the implementation so that it meets it on hosts with dash. `skip_specs: true` is declared.

## Impact

- `claude-manager-core.el`: `claude-manager-core--end-orphan` and a new function that returns the script.
- New tests in `test/claude-manager-remote-core-test.el` (or a new file of tests for the script).
- `manifest.scm`: `dash`.
- Unblocks PR #19 (`add-github-ci`), whose `test (31.1)` job fails in T100 and T101 because of this bug.
