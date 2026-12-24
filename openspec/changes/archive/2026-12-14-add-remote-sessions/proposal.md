# Proposal

## Why

Today the panel only manages `claude` sessions that run on the same machine as Emacs. The user needs some sessions to run on another machine (their Mac, SSH alias `mac`) to use what is installed there, while still seeing and operating them from the panel of their local Emacs, sorted by attention just like the local ones.

## What Changes

- Creating a session by choosing a TRAMP directory `/ssh:<host>:<path>` launches `claude`, unmodified, **on the remote host**, inside a terminal of the local Emacs, through `ssh`. Emacs still runs only on the local machine; the remote does not need Emacs.
- The hook events of the remote session return to the local Emacs over a Unix socket forwarded with `ssh -R`, which is specific to each launch. On the remote, the hook script delivers the event with `nc -U`, not with `emacsclient`.
- Before creating or resuming a remote session, a preflight is run on the host, with a time limit. It checks that the host responds, that the directory exists and that the remote programs are present (`claude`, `jq`, `base64`, `timeout` and `nc` with `-U`). If something fails, it refuses with an error that names it, without launching anything or registering the session.
- The generated title (`ai-title`) of a remote session is read from the transcript on the remote asynchronously, as best effort, with the directory name as fallback. Neither the event handler nor the panel does synchronous remote I/O.
- The preflight also verifies that `claude` is logged in on the remote. On macOS, the credentials are in the keychain, which an SSH session can only use after `security unlock-keychain`. If the keychain is locked, Emacs asks for the password in the minibuffer, as TRAMP does, without it going through arguments, disk or the terminal.
- If the session ends because the SSH connection was lost, the panel shows it differently from a normal exit of `claude`. The remote session can be resumed with `R`. If its previous process is still alive on the remote, the system offers to kill it before resuming.
- Killing a session leaves no processes or sockets on the remote: a watchdog in the remote command ends the session when its connection closes.
- The tags of a remote session are computed on the remote, with the root of the git repository as project root.
- The registry stores the remote session with its TRAMP directory in `:dir`. The file format does not change: there are no new keys and no version change.
- `~/.claude/settings.json` is never modified, neither the local one nor the remote one: hooks are still passed per session with `--settings`, and the script travels inside the hook command, without installing anything on the remote.

## Capabilities

### New Capabilities
- `remote-sessions`: launch, observe, kill and resume from the local panel Claude Code sessions that run on another host over SSH. It includes the preflight on the remote, the return event channel, reading the remote title, the loss of the connection and the persistence of the remote session.

### Modified Capabilities
<!-- None: the requirements of `session-panel` (states, order, rows, name, persistence, non-blocking) also apply unchanged to remote sessions; what is specific to remote lives in `remote-sessions`. -->

## Impact

- **Code:**
  - new module `claude-manager-remote.el`: parsing the TRAMP path, quoting for the remote shell, the preflight, generating the remote settings and reading the title asynchronously;
  - `claude-manager-core.el`: choosing the local or remote path when creating and resuming;
  - `claude-manager-hooks.el`: the hook command with the embedded script;
  - `bin/claude-manager-hook`: the delivery branch with `nc`;
  - `claude-manager-host-claude-code.el`: exposing the process exit code;
  - `claude-manager-panel.el`: showing the lost connection mark.
- **Hosting contract:** one operation is added to read the exit code. The rest does not change, and the `claude-code.el` backend is reused by launching `ssh` as the program.
- **Dependencies:**
  - local: `ssh` (OpenSSH);
  - remote: `claude` logged in, `jq`, `base64`, `timeout`, `nc` with `-U` and a POSIX shell; on macOS, also `security`.
- **Tests:**
  - an `ssh` stub in `test/bin/`, which simulates the remote and the socket forwarding;
  - the current `claude-pipeline-stub`, used as the remote `claude`;
  - optionally, a test against `ssh localhost` that does not run by default.
- **Out of scope:** TRAMP methods other than `/ssh:` (for example `sudo` or `docker`), multi-hop paths, sessions that survive the loss of the connection (tmux or dtach on the remote) and the remote needing Emacs.
