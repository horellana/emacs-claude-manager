# Remote sessions

With a directory `/ssh:host:/path` instead of a local one, `claude` runs on that
host over SSH and is shown in an `eat` terminal of your Emacs. The remote host does
not need Emacs or `emacsclient`: hook events come back through a Unix socket that
`ssh -R` forwards to the private event channel of your Emacs (see
[Event channel security](how-it-works.md#event-channel-security)), and it only exists while the
session is alive. The panel shows them next to the local ones, with the same
states and the same order.

## Remote host requirements

- `claude`, logged in with your account on that host.
- `jq`, `timeout` and `nc` with Unix socket support (`-U`). A GNU netcat without
  `-U` does not work; the macOS `nc` does.
- A POSIX shell (`sh`).
- Optional, for the `WT` column: `git` 2.31 or later and `du`. Without them, `WT`
  shows `?`.
- On macOS, also `security`.
- SSH access without prompts (keys or agent): connections use `BatchMode=yes`, so
  they cannot ask for an SSH password.

Programs are looked up with the remote user's login shell, so they do not need to
be in the `PATH` of a plain `ssh host command` (for example, `claude` in
`/opt/homebrew/bin` on a Mac).

## Using them

With `c`, choose a TRAMP `ssh` directory; with `R`, `k` and `x` you resume, kill
and forget as in a local session:

```
/ssh:mac:/Users/hector/proyecto
/ssh:hector@mac#2222:/Users/hector/proyecto
```

The format is `/ssh:[user@]host[#port]:/path`. The host can be an alias from
`~/.ssh/config`, with its `HostName`, `User`, `Port` or keys. A directory with
spaces, quotes or `$` in its name works the same.

Only the direct `ssh` method is supported. Multi-hop paths (`/ssh:a|ssh:b:/x`) and
other methods (`sudo`, `docker`, etc.) are not: they are rejected with an error,
without launching anything. The program that runs is `claude-manager-ssh-program`
(`"ssh"` by default).

Tags come from the root of the remote directory's git repository, with the same
rule as locally; outside a repository, only the name of the directory. The session
name follows the same priority as locally, and the title Claude generates arrives
through the terminal title (without extra reads) and, as a fallback, is read from
the remote transcript over SSH, as best effort and without blocking Emacs.

The remote terminal uses `TERM=xterm-256color`, because the host does not have the
`eat` terminfo. Change it with `claude-manager-remote-term`.

## Preflight check

Before creating or resuming a remote session, a single asynchronous `ssh` call is
made, capped at 10 s, which checks that the host responds, that the directory
exists, that the programs above are there and that `claude` is logged in. If
something fails, the error names the host and what is missing, nothing is launched
and no new row is left behind. While it lasts, Emacs stays free and the row shows
the step of the operation (see
[Operations in progress](usage.md#operations-in-progress)); opening the panel, loading the
registry and receiving events never touch the network.

## macOS keychain

On macOS, `claude` stores its credentials in the keychain, which may be locked
over SSH. If the Mac has a graphical session open, the keychain is already unlocked
and nothing is asked. If not (for example, after a reboot without logging in to the
desktop), the operation pauses in `CONFIRM`; with `R` on the row, Emacs asks in
the minibuffer for the Mac's login password, without showing it, and checks it
before launching anything: if it is wrong, there is an error that names the host
and the session is not created. A password with control characters is refused in the
same way.

When the session starts, macOS asks for the password again in its terminal, before
Claude Code starts, and Emacs types it there once. The password is not shown, but the
line `password to unlock default: ` may stay visible at the top of the terminal. If you
type in that terminal first, Emacs leaves the answer to you. If
macOS refuses it, Claude Code does not start, the terminal says that the keychain
could not be unlocked and the row moves to `DEAD`. If macOS does not ask within 30
seconds, Emacs forgets the password: if the request appears later, type it in the
terminal or kill the session with `k`.

The password is only kept in memory after that if `password-cache` is not nil, and
then for `password-cache-expiry`; with `password-cache` set to nil it is asked every
time. It is never written to disk and does not appear in the arguments of any process
or in the terminal.

## Connection loss and resuming

SSH reports a dropped connection in about 45 s (`ServerAliveInterval`); the
session then moves to `DEAD (connection)`, which is distinct from a normal exit of
Claude (`DEAD`). `R` resumes the conversation on the same host and directory,
keeping name and tags.

If after the drop the remote `claude` is still alive (`sshd` may take a while to
notice), `R` leaves the row in `CONFIRM` and, with another `R`, asks whether to
kill that process. If you answer no, no second process is launched and the session
is still `DEAD`; if you answer yes, it is sent TERM, up to 10 s are waited, and
only then is it relaunched. If it does not end, there is an error and the session
is still `DEAD`.

`k` kills the session; the remote process and its socket disappear within a few
seconds. If you resume with `R` right after `k`, the remote process may take a
while to end: for about 12 s after the `k`, `R` rechecks the host once per second
before asking whether to kill the conversation that is still active; meanwhile the
row shows `RESUMING` and Emacs stays free.

## Security

While a remote session is alive, the socket forwarded with `ssh -R` is that of this
Emacs's event channel (not the Emacs server, which is no longer used), in
`~/.cache/claude-manager` on the remote host. That channel only accepts one-line
JSON messages with events, never answers and never evaluates anything: a process on
the remote host that reaches it cannot execute code in your Emacs. What it can do,
just as locally, is send fake events (see [Event channel security](how-it-works.md#event-channel-security)).

## Claude configuration on the remote

Your `~/.claude/settings.json` is never modified, neither locally nor on the remote
host: the hooks travel in a `--settings` of that session, with the script embedded,
so nothing is installed on the remote. Only the `~/.cache/claude-manager` directory
(0700) and the sockets of live sessions exist there. A `claude` launched by hand on
the host does not appear in the panel.

## Limitations of remote sessions

- No multi-hop or methods other than `ssh` (see above).
- No persistence after a drop: the remote session lives and dies with its SSH
  connection. There is no `tmux` or `dtach`; `R` resumes the conversation, not the
  process.
