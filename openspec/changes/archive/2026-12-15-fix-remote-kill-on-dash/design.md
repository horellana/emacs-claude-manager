# Design

## Context

- `claude-manager-core--end-orphan` (`claude-manager-core.el:338`) builds an `sh` script that sends TERM to the group, waits up to 10 s with `kill -0` and exits with 1 if the group is still alive. It is run by `claude-manager-remote--run` with `claude-manager-remote--login-command`, which passes it to `/bin/sh -c` on the host.
- Measured behavior of `kill` with a real process group:

  | form | dash | bash |
  |---|---|---|
  | `kill -TERM -- -G` | error (rc 2) | ok |
  | `kill -TERM -G` | ok | ok |
  | `kill -0 -- -G` | error (rc 2) | ok |
  | `kill -0 -G` | ok | ok |
  | `kill -s TERM -G` | error | ok |

- In the tests, the ssh stub runs the commands locally with the machine's `/bin/sh`: bash on Guix, dash on the Ubuntu runner.

## Goals / Non-Goals

**Goals:**
- That ending the orphan works with dash and with bash.
- That a test fails locally, and not only in CI, if a form that dash does not accept appears again.

**Non-Goals:**
- Reviewing the portability of all the remote scripts (the watchdog already uses the portable form; the preflight uses `pgrep -f`).
- Supporting shells that are not POSIX as `/bin/sh`.

## Decisions

### D1. `kill -SIG -PGID` without `--`

It is the shortest form that works in dash and in bash, and it matches the one the watchdog already uses.

- Rejected alternative: `pkill -TERM -g PGID` and `pgrep -g PGID`. They also work, but add a dependency of the host (procps on Linux) without gaining anything.
- Rejected alternative: `kill -s TERM -- -PGID`. dash accepts it, but the `-s` form with a negative PID without `--` fails in dash, and it is easy to break when editing.

### D2. The script comes from a pure function

`claude-manager-core--end-orphan-script (pgid)` returns the text of the script. `--end-orphan` uses it without changing anything else.

That way a test can run the script with `dash -c` and with `bash -c` against a real group created with `setsid`, and check:
- that the group ends and the script exits with 0;
- that, if the group ignores TERM, the script exits with 1 (with the wait time reduced by the test, or accepting the ~10 s if the test goes as `:slow`).

### D3. `dash` in `manifest.scm`

The test looks for `dash` with `executable-find`. If it is not there, the test fails with a clear message instead of being skipped, so that it does not silently go unrun. In CI, `dash` already exists on Ubuntu.

## Risks / Trade-offs

- [The watchdog of `--launch` or another remote script could have another non-portable form.] → Out of scope. The watchdog already uses `kill -HUP -$g`, which works in dash; if another case appears, a separate change is opened.
- [macOS: its `/bin/sh` is bash in POSIX mode.] → The chosen form works in bash; the real `mac` host is still covered by the manual test with `CLAUDE_MANAGER_TEST_SSH_HOST`.
