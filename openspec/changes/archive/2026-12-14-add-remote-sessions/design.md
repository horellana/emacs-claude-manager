# Design

## Context

See `proposal.md` (Why) and `specs/remote-sessions/spec.md` (requirements).

Facts verified on 2026-12-14 that constrain the design:

- **Launch.** `claude-code--start` calls `eat-make program switches`, and `eat-exec` creates the process with `make-process … :command ("/usr/bin/env" "sh" "-c" "stty …; exec \"$@\"" ".." program switches…) :file-handler t` (eat 0.9.4, eat.el:6976). It does not go through a user shell: the arguments reach `program` intact.
- **eat with a TRAMP `default-directory`.** Because of that `:file-handler t`, TRAMP launches the process on the remote: it was tested against `mac`, with pty and propagating the exit code. On that path, however, there is no way to add `-R`, `claude-code--start` does a local `executable-find` and `TERMINFO` points to `/gnu/store`.
- **Cost of TRAMP**, one sample of each case (it is not a benchmark): connecting cold and doing a `stat` took 0.89 s; a `stat` with the connection already open, 0.25 s. Both are synchronous calls, so they block Emacs.
- **Host `mac`** (macOS 27.2.1, arm64, OpenSSH 10.5p1):
  - with `ssh mac cmd`, the PATH is `/usr/bin:/bin:/usr/sbin:/sbin`;
  - `claude` 2.1.332 is in `/opt/homebrew/bin`, which only appears with `$SHELL -l` (zsh); locally there is 2.1.346;
  - there are `/usr/bin/jq` (1.7.1-apple), `/usr/bin/base64` (BSD), `/usr/bin/timeout` and `/usr/bin/nc`, Apple's variant, which accepts `-U` but has no `-N`;
  - `sshd_config` changes no value of `StreamLocal*`, `AllowTcpForwarding` or `ClientAlive*`, so the defaults apply: Unix socket forwarding allowed, `StreamLocalBindUnlink no` and `ClientAliveInterval 0`.
- **Emacs server protocol**, tested with `nc -U -N` (netcat-openbsd) against Emacs 31.1:
  - `-nowait -eval (claude-manager-hook-receive&_"ID"&_"B64") ` followed by a newline evaluates the call, and the server replies `-emacs-pid N` and `-print nil&n` and closes the connection;
  - each argument **must end in a space**: without it, the server logs `request did not end in SPC` and discards the request without notice.
- **`sun_path` on macOS** allows 104 bytes. `$TMPDIR` is about 49 characters long, and with a UUID and a suffix the limit is exceeded.

Results of the spikes against `mac` (2026-12-14):

- **S1 (large `--settings`):** a JSON of about 27 KB, with the script embedded in the 10 events, is accepted. `claude` 2.1.332 does not know `Interrupt`: it warns ("Unknown hook event "Interrupt" was ignored"), ignores that entry and applies the rest. The hooks run: `UserPromptSubmit`, `StopFailure` and `SessionEnd` arrived. There is no need to filter events by version.
- **Authentication:** over `ssh`, with or without `-tt` and with `$SHELL -lc`, `claude auth status` gives `loggedIn: false`. The credentials are in the keychain (`security find-generic-password -s "Claude Code-credentials"` finds them), but `security show-keychain-info` fails with `User interaction is not allowed`. In the same connection, `security unlock-keychain </dev/null` (or with a wrong password) returns 0 and afterwards `loggedIn` becomes `true`: with the graphical session open the keychain is already unlocked and the call only enables it for that security session. The effect lasts only for that connection. The exit code of `security` is no use to know whether it worked; `claude auth status` has to be checked. It was not tested with the keychain actually locked (S7).
- **S3 (permissions):** the forwarded socket ends up as `srw-------`, owned by the user. It could not be tested with another uid (`sudo` asks for a password). When `ssh` ends the socket is **not** deleted.
- **S4 (kill):** on killing the local `ssh` with HUP, TERM or KILL, the pty's `sshd-session` ends, but the `-c` shell and its child stay alive, adopted by launchd, 22 s later; the `trap … HUP` does not run and the socket remains. On macOS, closing the pty does not deliver SIGHUP to the session. That is why the watchdog of D1 exists. Repeated with the watchdog (task 1.8, `sleep` instead of `claude`): with HUP, TERM and KILL to the local `ssh`, the remote process and the socket disappear in 2 to 3 s; after a normal exit no watchdog remains. With the final form (`exec /bin/sh -c`, group taken with `ps -o pgid=` and parent of the leader with `ps -o ppid=`), repeated against `mac` with zsh as login shell: HUP and KILL to the local `ssh` leave the remote without process or socket in 2 to 3 s.
- **S6 (Apple's `nc`):** without `-N`, it delivers the event and ends by itself in less than 1 s, after `-emacs-pid N` and `-print nil&n`. Without the final space, the server replies only `-emacs-pid` and discards the request.

## Goals / Non-Goals

**Goals:**
- Reuse unchanged the `claude-code.el` backend, the state machine, the handler and the panel. Remote must be a launch path and an event transport, not a second system.
- That the remote event channel shares the fate of the session: it is born and dies with its SSH connection.
- Zero persistent state on the remote, except the sockets of live sessions and their directory.

**Non-Goals:**
- Surviving the loss of the connection by keeping the remote process alive (tmux or dtach).
- Using TRAMP as transport for the process or the events.
- Sharing a single SSH connection between sessions (ControlMaster).

## Decisions

### D1. The same backend, with `ssh` as the program
A remote session uses a second instance of the existing backend, `(claude-manager-host-claude-code-create :program "ssh")`, and calls it with:

- `dir` = a local directory (the user's HOME);
- `args` = `-tt -o ExitOnForwardFailure=yes -o ServerAliveInterval=15 -o ServerAliveCountMax=3 -o ConnectTimeout=10 -R <S>:<L> [-p PORT] [-l USER] HOST -- <remote command>`.

The remote command is a single string, which the user's login shell interprets with `-c`:

`p=$PPID; ( while kill -0 "$p" 2>/dev/null; do sleep 5; done; rm -f <S>; kill -HUP -$$; sleep 5; kill -KILL -$$ ) & w=$!; trap 'kill "$w" 2>/dev/null; rm -f <S>' EXIT; [<D11 unlock>;] cd <DIR> && TERM=<term> <claude-abs> <claude args…>`

All values go in single quotes with the POSIX quoting of D2. `exec` is not used, because the shell has to stay alive for the `trap` and the watchdog.

- **Watchdog:** S4 showed that on macOS, when the connection closes, the shell and `claude` are orphaned. The watchdog checks every 5 s that the parent `sshd-session` (`$PPID`, saved before the subshell) is still alive. When it dies, it deletes the socket and ends the shell's process group (HUP and, 5 s later, KILL). With `-tt` the `-c` shell is the leader of its group, and `claude` and the watchdog are in it. On a normal exit, the `trap … EXIT` kills the watchdog and deletes the socket. It has to be verified again (task 1.8).
- **Limit:** the watchdog depends on `sshd` noticing the close. If the network is cut, with `ClientAliveInterval 0` the `sshd-session` can stay alive until the TCP keepalive acts, and with it the orphaned session (see D6).
- **Keychain unlock:** only if the preflight said `os=Darwin`; see D11.

- **Alternative A:** TRAMP `default-directory` and let eat launch through `:file-handler`. Rejected because it does not allow `-R`, couples the launch to TRAMP and eat at once, and leaves a local `executable-find` and a local `TERMINFO`.
- **Alternative B:** a wrapper script in `claude-code-program`. It is equivalent, but adds a file and double quoting without gaining anything, because eat already receives argv without going through a shell.
- **Alternative C:** a new backend on eat. It would lose the keymap and the faces of `claude-code.el`, which are the reason for the current backend.
- **Dependency on `claude-code.el` internals:** none new with respect to today.
- **Accepted cost:** the buffer is named after the local directory, not the remote one. It is cosmetic.

### D2. Module `claude-manager-remote.el`
It gathers everything specific to SSH, so that the rest of the package only asks whether a `dir` is remote (`file-remote-p` on the string, without connecting):

- **`--parse`:** interprets `/ssh:[user@]host[#port]:/path` with `tramp-dissect-file-name`. It rejects other methods and multi-hop paths with `user-error`.
- **`--quote`:** POSIX quoting with single quotes (`'` becomes `'\''`). `shell-quote-argument` is not used, as it depends on the local system and not on the remote one.
- **`--preflight`** (D4), **`--settings`** (D5) and **`--read-title`** (D7).

### D3. One forwarded socket per launch
- **Remote path:** `~/.cache/claude-manager/<id-emacs>-<nonce>.sock`, with the `~` already expanded by the preflight; on `mac` it is 84 bytes long, below the limit of 104. The nonce is 8 random hexadecimal characters.
- **Why the nonce:** `StreamLocalBindUnlink` on the remote side is decided by `sshd_config`, which has it as `no`, so an orphaned socket would prevent the bind. Besides, resuming uses the same Emacs id.
- **Permissions:** the preflight creates the directory with `mkdir -m 700` and checks that it belongs to the user. If it already exists and belongs to the user, it sets it to 0700 with `chmod`; if it belongs to another user, `user-error` naming the host and the directory. With `StreamLocalBindMask 0177`, the client's default, the socket ends up as 0600.
- **Cleanup:** the `trap` of D1 deletes the socket on exit, and the preflight deletes the `<id-emacs>-*.sock` of a session that has no live process.
- **`ExitOnForwardFailure=yes`:** if the forwarding fails, for example because sshd has it disabled, ssh ends and the error is seen in the buffer. It is better than a session without events, stuck in ESPERA (idle).
- **`<L>`** is the socket of the local server, `claude-manager-hooks-socket`.
- **Alternative:** TCP forwarding with `server-use-tcp`. Rejected because it forces an authentication file and opens a port.
- **Alternative:** a tunnel shared per host (a separate `ssh -N -R`, or `-O forward` over ControlMaster). Rejected because it has its own life cycle and its own reconnection, and does not share the fate of the session.

### D4. Preflight: a single `ssh`, synchronous and with a time cap
When creating or resuming, `ssh -o BatchMode=yes -o ConnectTimeout=5 [opts] HOST -- <script>` is run with `call-process` and a cap of 10 s. The script runs with `$SHELL -lc` so that the PATH includes the login one, and returns `key=value` lines:

- `os`, from `uname -s`;
- the absolute path of `claude`, `jq`, `base64`, `timeout` and `nc` (`command -v`), and on Darwin also `security`;
- `auth`: on Darwin it first runs `security unlock-keychain </dev/null`, then `claude auth status`. It gives `ok` if `loggedIn` is true, `locked` if it is Darwin and false, and `none` otherwise. The exit code of `security` is ignored (see Context);
- whether `nc` accepts `-U`;
- `HOME` and, with `cd DIR && pwd -P`, whether the directory exists and what its physical path is;
- `git -C DIR rev-parse --show-toplevel`, only when creating (for the tags, D8);
- when resuming, whether there is a live process with `--session-id ID` or `--resume ID` (`pgrep -f`), and its process group;
- in addition, it creates the socket directory and deletes the orphaned sockets of the session.

If something is missing, `user-error` naming the host and what is missing. `auth=none` is a `user-error` saying that `claude` is not logged in on that host; `auth=locked` goes to D11. The resolved absolute paths are used in the launch and in the hooks, just as today `claude-manager-hooks-programs` resolves the local paths at launch.

- **Why synchronous:** the user triggers it, it takes around 1 s and it has a cap. Making it asynchronous would force creating and resuming in two phases, without the user gaining anything.
- **Alternative:** check with TRAMP (`file-directory-p`, `executable-find … t`). Rejected because these are several synchronous calls of about 0.25 s each and they can hang up to `tramp-connection-timeout`.

### D5. Hook script embedded in the command, with delivery through `nc`
- **Remote sessions:** the command of each hook is `sh -c '<contents of bin/claude-manager-hook>' claude-manager-hook ID S --nc JQ BASE64 TIMEOUT NC`, with the paths from the preflight.
- **Local sessions:** the current command is kept, with the path of the local script and delivery with `emacsclient`.
- **Changes in the script:** a `--nc` mode is added, which validates and uses the given paths just like the 6-argument mode. In that mode it builds the request `-nowait -eval (claude-manager-hook-receive&_"ID"&_"B64") ` plus a newline (ID is an already validated UUID and B64 only carries `[A-Za-z0-9+/=]`, so converting the spaces into `&_` is enough). It sends it with `timeout 60 nc -U S`, detached and with output and errors to `/dev/null`, as today.
- **Closing the connection:** with `-nowait` the server closes after replying, so `nc` ends without needing `-N`. Confirmed with Apple's `nc` (S6).
- **Why embedded:** there is nothing to install or version on the remote, and the text that runs is that of the file, which the script's tests already cover. The cost is a `--settings` of about 15 KB.
- **Alternative:** install `~/.cache/claude-manager/hook-<sha256>.sh` just once. It was plan B if the large JSON caused problems; S1 showed that it does not.
- **Why `nc` and not `emacsclient`:** the remote does not need Emacs. In exchange we depend on the internal protocol of `server.el` (Hyrum's Law), so an integration test against a real server pins the format, including the final space.

### D6. End of the process: exit code and lost connection
- **Hosting contract:** an operation is added, `claude-manager-host-exit-status (handle)`, which returns the exit code, or nil while the process is alive. The `claude-code.el` backend stores it in the sentinel, and the fake backend implements it too.
- **Detection:** if the session is remote and ssh exited with 255, `core` marks the session as `:lost-connection t`, only in memory. The panel then shows "MUERTA (conexión)" (dead, connection), although the state is still `dead`: the order and the state machine do not change.
- **Time:** `ServerAliveInterval=15` and `ServerAliveCountMax=3` detect the cut in about 45 s, within the 60 s the spec asks for.
- **S5 measured (2026-12-14, against `mac`, tasks 1.5 and 1.8):** cut simulated by freezing with SIGSTOP an `nc` used as `ProxyCommand` (traffic stops in both directions, without root), with `sleep` instead of `claude`. The local `ssh` exited with **255 after 56 s**: within the 60 s, with little margin. On the remote, the process and the socket **are still alive** 30 s later: `sshd` does not detect the cut (`ClientAliveInterval 0`) and the watchdog does not fire, because its `sshd-session` is still alive. That orphan is the case covered by the offer to kill it when resuming.
- **Test with real `claude` (2026-12-14, against `mac`, `claude` 2.1.332, tasks 1.2 and 7.3):** driven from a batch Emacs that writes into the eat terminal.
  - Works: create (0.4 s), a complete turn `working` → `done` with the hooks arriving over the forwarded socket, `k` with no remote process or socket in less than 1.5 s, network cut → "MUERTA (conexión)" in 46–58 s, `R` with a live orphan (asks and resumes), `~/.claude/settings.json` of the Mac unchanged. Repeated in Emacs `-nw` (with command loop): Stop → idle timer → remote `tail` → title "Confirmación simple" in the panel. With `--permission-mode default`: the session moves to `needs-permission`, on approving it goes back to `working` and ends in `done` (the requested file was created on the Mac).
  - TERM: see D9 (S2).
  - **Defect 1:** with `-tt`, `security unlock-keychain` reads the password from the tty and not from standard input, so the launch stays stopped at `password to unlock default:` until Enter is pressed. It also affects the minibuffer password (D11), which is written to standard input and ignored. The preflight does not suffer from it because it has no tty. Tested on `mac`: with `perl -MPOSIX -e 'POSIX::setsid(); exec @ARGV' security unlock-keychain` (without a controlling tty) it reads standard input and does not stop. **Fixed:** the launch runs `security` that way (without perl, as is); repeated against `mac`: the session starts without the password prompt.
- **S7 (2026-12-14, tasks 1.7 and 7.3, closed with a limitation):** with the keychain of `mac` locked (`security show-keychain-info` replies "User interaction is not allowed"), `claude auth status` over ssh stays at `loggedIn: true`: this `claude` stores the credentials in `~/.claude/.credentials.json` and does not read them from the keychain. On this Mac the password path is never activated, and that file was not moved to force it. What is verified: without a tty, `security` reads standard input (S1 and the preflight); with `-tt`, only if it runs without a controlling terminal, and the launch does that (Defect 1). The right password, the wrong one and the retry are covered only by the tests with the fake `security`, which now imitates the tty read of macOS. That the minibuffer password unlocks a real keychain has not been seen.
  - **Defect 2:** the Mac's `claude` 2.1.332 does not know the `Interrupt` event and shows "Settings Warning" at startup, which has to be closed with Enter; the rest of the hooks stay active. The local `claude` (2.1.346) does accept it. `claude update` on the Mac does not update: it is installed by the Homebrew cask `claude-code`, which is at 2.1.332; the warning will disappear when that cask reaches a version that knows `Interrupt` (or by switching to the cask `claude-code@latest`).
- **Resume with a live process:** if the preflight finds with `pgrep` a live `claude` of that conversation (for example, after a cut that `sshd` did not detect), `core` asks with `y-or-n-p` whether to kill it. If not, `user-error` saying that the conversation is still active on the host. If yes, a second synchronous `ssh`, with a cap of 15 s, sends TERM to the process group found, waits up to 10 s for it to disappear and, if it is still there, `user-error` without launching anything. Only then is it launched with `--resume`.
- **Kill:** `claude-code--kill-buffer` kills the local ssh. S4 showed that this is **not** enough on macOS: the watchdog of D1 covers it, ending the remote session in about 5 to 10 s.

### D7. Remote title: asynchronous read
When `Stop` or `StopFailure` arrives in a remote session, `core` launches `make-process` with `ssh -o BatchMode=yes -o ConnectTimeout=5 HOST -- tail -c 65536 <transcript_path in quotes>`:

- a timer kills it after 15 s;
- the sentinel passes the output through `claude-manager-naming--line-title` and applies `--update-title`;
- there can only be one read in progress per session.

Failures are ignored and the fallback name stays. TRAMP does not intervene: with an open connection it would block about 0.25 s on each turn.

### D8. Tags and persistence without touching the format
- **Tags:** they come from the preflight's `git rev-parse --show-toplevel`, with the same rule as D7 of the first version (root, plus the leaf if it is different). Outside a repository, only the leaf. `project.el` is not used on remote because it would go through TRAMP synchronously.
- **`:dir`:** stores the canonical TRAMP path, `/ssh:mac:/Users/hector/proyecto`. There is no new key and no change of `:version 1`, because `file-remote-p` on the string is enough to know that the session is remote.
- **Loading the registry and opening the panel** do not touch the network: they only work with strings (`naming--leaf` works the same on TRAMP paths).
- **Backward compatibility:** if a previous version reads the registry, the entry is valid, but on resuming it it would launch through TRAMP without working hooks. The session would not receive events, although no data is lost. It is accepted because there is a single user and no distribution.
- **Alternative:** `:host` plus a local `:dir`. It would fail more cleanly on an old version, but it duplicates the identity of the directory and breaks with the way Emacs works.

### D9. `TERM` on the remote
The remote does not have eat's terminfo. The remote command sets `TERM=xterm-256color` and `COLORTERM=truecolor`, configurable with `claude-manager-remote-term`. **S2 (2026-12-14, against `mac`, `claude` 2.1.332, Emacs `-nw`):** `mac` does not have the `eat-truecolor` terminfo. With `TERM=eat-truecolor` `claude` starts, but draws less: 156 box characters against 160 and 4 distinct colors in the eat faces against 5. With `xterm-256color` no stray escape sequences remain. `xterm-256color` stays. The colors were counted in the buffer faces; nobody looked at them on screen.

### D11. Keychain password from the minibuffer
If the preflight returns `auth=locked`, the Mac's keychain is really locked (for example, after rebooting without logging into the graphical session):

- **Asking for it:** `core` asks for it with `password-read` (`read-passwd` plus `password-cache`), with the key `claude-manager:<host>`. It is the mechanism TRAMP uses, and it respects `password-cache-expiry`.
- **Delivering it:** the remote command of D1 requests it over the already existing forwarded socket, with `nc -U <S>` and the request `-eval (claude-manager-remote-password&_"NONCE") `. Emacs replies with the password in base64 only once per nonce, and only if that nonce is waiting for a password. The remote decodes it with `base64 -D` and passes it to `security unlock-keychain` on stdin with `printf` (builtin). It does not appear in arguments, disk or pty, and it does not depend on the text of the macOS prompt.
- **Verify before launching:** with the password read, a synchronous `ssh -o BatchMode=yes` (without tty, cap of 10 s) passes it on stdin to `security unlock-keychain` and runs `claude auth status`. If it is still false, it is removed from `password-cache` and a `user-error` naming the host is raised, without launching anything or registering a row. That way a wrong password is detected before creating anything, like any other preflight failure.
- **Failure at launch:** if the session's unlock still fails (for example, the keychain was locked again in between), the remote command writes `claude-manager: keychain-unlock-failed` and exits with 3. The session ends up MUERTA (dead) like any exit of `claude`, and the password is removed from `password-cache`.
- **Not verified (S7):** that `security unlock-keychain` reads the password from stdin with the keychain locked, without tty (verification) and with tty (`-tt`, launch). If with a tty it reads it from `/dev/tty`, the remote command runs it with input and output redirected and without a controlling terminal; if that does not work either, a new decision is needed.
- **Alternative:** detect the macOS prompt in the eat buffer and send the password with `process-send-string`. Rejected: it depends on the text of the prompt, competes with eat for the output and, if the password arrives before echo is disabled, it is seen in the terminal.
- **Alternative:** a `claude setup-token` token exported as `CLAUDE_CODE_OAUTH_TOKEN`. Rejected because it forces storing a long-lived secret on the remote.

### D10. Tests
- **`test/bin/ssh-stub`.** The backend uses it through `claude-manager-ssh-program`. The stub:
  - interprets `-R S:L`: creates S as a symlink to L and does **not** delete it on exit, like real `ssh` (S3); if S already exists or its directory is missing, it exits with 255, like `ExitOnForwardFailure=yes`;
  - ignores `-o`, `-tt`, `-p` and `-l`;
  - runs the remote command with `sh -c` in a temporary HOME, which acts as the "remote";
  - simulates the preflight with a controlled PATH and allows forcing the code 255;
  - simulates `uname` and a fake `security`/`claude auth status` for the `ok`, `locked` (with right and wrong password) and `none` cases.
- **The remote `claude`** is `test/bin/claude-pipeline-stub`. It runs the real hook command (the embedded script with `--nc`) and requires `netcat-openbsd` in `manifest.scm`.
- **Hosting contract suite** against the backend with `:program ssh-stub`.
- **Unit:** quoting (spaces, `'`, `$`, double quotes, newlines, UTF-8), TRAMP parsing and rejections, the parser of the preflight output and the "MUERTA (conexión)" mark.
- **Protocol tests with `nc`:** correct delivery, and that a message without the final space is discarded. The latter documents Hyrum's Law.
- **`:ssh` test against a real host**, disabled by default: it is enabled with `CLAUDE_MANAGER_TEST_SSH_HOST` (for example `mac`; on this machine there is no `sshd`). It covers the preflight and event delivery by running the generated hook command over the real forwarded socket; it does not launch `claude`, because the preflight resolves the real `claude` from the login PATH. Launching on a real host is covered by manual test 7.3.

## Risks / Trade-offs

- [Different versions of `claude` (remote 2.1.332, local 2.1.346)] → S1: the remote ignores `Interrupt` with a warning and accepts the rest. The warning is accepted; there is no filtering by version.
- [The forwarded socket is the Emacs server, which evaluates any expression] → Any process of the same uid on the remote can run code in the local Emacs while the session lives. It was already so with the local socket; the socket is 0600 (S3). Accepted: the remote user is the same user.
- [The keychain password goes through the socket] → Only once per nonce and only if it was asked for; on the remote it lives in a shell variable and is delivered on stdin. Pending S7.
- [After a cut that `sshd` does not detect, the remote `claude` can stay alive for hours] → When resuming, killing it is offered (D6).
- [The `server.el` protocol is internal] → Integration test that pins the format. If it changes, the symptom is that remote events do not arrive, not an Emacs failure.
- [An orphaned `claude` after a cut can keep writing the transcript] → Check with `pgrep` when resuming (D6). It is only killed if the user accepts.
- [`nc` variants: GNU netcat has no `-U` and Apple's has no `-N`] → The preflight checks `-U`, and the design does not depend on `-N` (S6).
- [The preflight blocks Emacs up to 10 s if the host does not respond] → It only happens on a user action, with a cap and a message. The spec bounds it to 10 s.
- [The `--settings` with the embedded script is about 15 KB and is visible in `ps` and in `/hooks`] → It is acceptable. Plan B is the script installed with the hash in the name (D5).
- [The `trap` and the watchdog prevent using `exec`: there is an intermediate shell between sshd and `claude`] → S4 showed that closing the pty does not deliver SIGHUP on macOS; the watchdog ends the group. It is verified in task 1.8.
- [The buffer name shows the local directory] → It is cosmetic. It can be adjusted later with `claude-code--buffer-name` if it bothers.

## Migration Plan

There is no migration: the registry format does not change and local sessions stay the same. To revert, removing the module and the remote path is enough. The remote entries already saved would remain as MUERTA sessions that cannot be resumed and that can be forgotten with `x`.

## Open Questions

- Whether the buffer name of a remote session should include the host. It is cosmetic and does not affect the spec.
