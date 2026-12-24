# Tasks

## 1. Spikes on the real host (resolve risks before building)

- [x] 1.1 S1: launch on `mac` `claude` 2.1.332 with a `--settings` that includes the 10 events of `claude-manager-hooks--events` and the embedded script (about 15 KB). Verification: record in D5 or in Risks whether it starts, whether it warns of unknown events and whether the hooks run.
- [x] 1.2 S2: run `claude` via `ssh -tt mac` inside eat with `TERM=eat-truecolor` (without terminfo) and with `TERM=xterm-256color` plus `COLORTERM=truecolor`, and compare how it is drawn (colors, box characters, resizing). Verification: chosen value recorded in D9 and the open question on `TERM` closed.
- [x] 1.3 S3: with `ssh -R ~/.cache/claude-manager/x.sock:<local socket> mac`, check on the Mac that the socket ends up as 0600 and belongs to the user, and that another uid cannot connect (or, if there is no other user, that the permissions prevent it). Verification: result recorded in D3.
- [x] 1.4 S4: in an `ssh -tt` session with the `trap … ; cd … && claude` of D1, kill the local ssh (as `claude-code--kill-buffer` does) and check with `pgrep` on the Mac that no `claude` remains alive and that the socket was deleted. Verification: result recorded in D6.
- [x] 1.5 S5: simulate a cut (stop the local ssh with `kill -STOP` or cut the network) and measure how long ssh takes to exit and with what code, and whether the remote `claude` is orphaned. Verification: time and code recorded in D6. If the time exceeds 60 s, adjust `ServerAlive*`.
- [x] 1.6 S6: from the Mac, send the request of D5 with `/usr/bin/nc -U` (without `-N`) over a forwarded socket to a local test Emacs, and check that the event arrives and that `nc` ends by itself. Verification: result recorded in D5.
- [x] 1.7 S7 (manual, done by the user with the Mac locked or freshly rebooted without logging into the graphical session): check whether `printf '%s\n' "$pw" | security unlock-keychain ~/Library/Keychains/login.keychain-db` reads the password from stdin, without tty (`ssh mac`) and with tty (`ssh -tt mac`), and that with a wrong password `claude auth status` stays at `loggedIn: false`. Verification: result recorded in D11, and the open question of S7 closed.
- [x] 1.8 Repeat S4 and S5 with the watchdog of D1: kill the local `ssh` with HUP, TERM and KILL, and simulate a cut. Verification: in S4, within ≤ 15 s no process of the session or its socket remains on the Mac; in S5, time and exit code recorded in D6.

## 2. Hosting contract: exit code

- [x] 2.1 Add `claude-manager-host-exit-status` to the contract and implement it in the `claude-code.el` backend (stored in the sentinel) and in the fake backend. Verification: a new test of the contract suite checks nil while alive and the exact code (0 and 3) after `claude-manager-host-contract-finish`, and the suite passes with both backends.

## 3. Remote module: parsing, quoting and preflight

- [x] 3.1 Create `claude-manager-remote.el` with the parsing of TRAMP paths (method `ssh`, optional user, host and port) and the rejection with `user-error` of other methods and of multi-hop paths. Verification: ERT tests of `/ssh:mac:/x`, `/ssh:u@mac#2222:/x`, `/sudo::/x`, `/ssh:a|ssh:b:/x` and local paths.
- [x] 3.2 POSIX quoting with single quotes for the remote shell. Verification: an ERT test passes through `sh -c` arguments with spaces, `'`, `"`, `$`, `` ` ``, `\`, newlines and UTF-8, and checks that they arrive identical.
- [x] 3.3 Create `test/bin/ssh-stub` (D10): interprets `-R S:L` as a symlink, ignores `-o`, `-tt`, `-p` and `-l`, runs the remote command in the temporary HOME and allows forcing the code 255. Add `netcat-openbsd` and `openssh` to `manifest.scm`. Verification: an ERT test launches the stub with a command that writes its cwd and its arguments and checks both.
- [x] 3.4 Script and parser of the preflight (D4): absolute paths resolved with `$SHELL -lc`, `nc -U`, existing directory and its physical path, git root, live conversation (`pgrep`) and creation of the socket directory with cleanup of orphans; `os` (`uname -s`), `security` on Darwin and `auth=ok|locked|none` after `security unlock-keychain </dev/null` and `claude auth status`; when resuming, also the process group of a live conversation. All with a cap of 10 s and `user-error` naming the host and what is missing (`auth=none`: "Claude Code no tiene la sesión iniciada en HOST" (Claude Code is not logged in on HOST)). Verification: tests with `ssh-stub` for each scenario of "Preflight check on the remote host", including a host that does not respond (stub that sleeps), which must fail within ≤ 10 s, and for the scenario "Claude Code not logged in on the remote".
- [x] 3.5 Keychain password (D11): `password-read` with the key `claude-manager:HOST`, synchronous verification on stdin before launching, removal from `password-cache` if it fails, and delivery at launch over the forwarded socket (`claude-manager-remote-password`, only once per nonce and in base64). Verification: tests with `ssh-stub` and a fake `security` for "Keychain already unlocked", "Keychain locked", "Wrong password" and "Remembered password"; one test checks that the password does not appear in the arguments of the launched `ssh` or in the buffer, and another that a second request with the same nonce does not return it.

## 4. Remote event channel

- [x] 4.1 Add the `--nc` mode to `bin/claude-manager-hook` (D5): validates the given paths, builds the request with `&_` and the final space and sends it detached with `timeout 60 nc -U`. Verification: tests of `claude-manager-hook-script-test.el` that pass each fixture through `--nc` mode to a test Emacs server and check that it arrives; with the socket absent the script exits with code 0, without output and in less than 1 s; one test pins that a request without the final space is discarded.
- [x] 4.2 Generate the remote `--settings`: the command of each hook is `sh -c '<script>' claude-manager-hook ID S --nc …`, with the paths from the preflight. Verification: an ERT test parses the JSON, runs the command of an event with `sh -c` and a fixture against a test server, and checks that the event arrives.

## 5. Launch, kill and resume remote sessions

- [x] 5.1 In `claude-manager-core`, the remote path of `claude-manager-create`: preflight, socket with nonce, remote command of D1 (watchdog, `trap`, keychain unlock on Darwin, `cd`, `TERM`, absolute `claude`, `--session-id`, `--settings`), second instance of the backend with `:program` equal to `claude-manager-ssh-program`, tags from the git root (D8) and `:dir` with the canonical TRAMP path. Verification: pipeline test with `ssh-stub` and `claude-pipeline-stub` that goes through ESPERA → TRABAJANDO → NECESITA-PERMISO → TRABAJANDO → TERMINÓ (idle → working → needs permission → working → done), checks the remote cwd with a directory with spaces and `'`, and checks the tags and that `~/.claude/settings.json` of the "remote" HOME does not change.
- [x] 5.2 End by lost connection: in-memory `:lost-connection` mark when a remote session exits with 255, and "MUERTA (conexión)" (dead, connection) label in the panel without changing the order. Verification: ERT tests with `ssh-stub` forcing 255 (with mark) and 0 (without mark), and a panel test with the label.
- [x] 5.3 Resume a remote session: preflight with live conversation check and relaunch with `--resume`, keeping the name and tags. If the conversation is still alive, `y-or-n-p` to kill it (TERM to the group, wait of up to 10 s, `ssh` with a cap of 15 s) before relaunching. Verification: tests with `ssh-stub` for "Resume after a drop", "The conversation is still alive on the remote", "The user declines to end the remote process", "The user agrees to end the remote process", "The remote process does not end" and "Resume without remote dependencies".
- [x] 5.4 Two remote sessions on the same host and directory with distinct sockets. Verification: pipeline test with two sessions that checks that each event changes only its own row.
- [x] 5.5 Watchdog of D1. Verification: test with `ssh-stub` that kills the `ssh` (the stub acts as `sshd-session`) and checks that within ≤ 15 s neither the remote process nor the socket remains; and another that, on a normal exit, the watchdog does not stay alive.

## 6. Title and non-blocking

- [x] 6.1 Asynchronous read of the remote title (D7): `ssh … tail -c 65536`, timeout of 15 s, only one read in progress per session, without TRAMP. Verification: tests with `ssh-stub` and the fixtures of `test/fixtures/transcripts/` (with title, without title, file absent, host that does not respond), and a test that checks that the function that schedules the read returns in less than 50 ms with a stub that sleeps 5 s.
- [x] 6.2 Open the panel and load the registry with remote sessions without touching the network. Verification: an ERT test loads a registry with `/ssh:` entries with `tramp-mode` disabled and checks that the panel is drawn with those sessions MUERTA (dead), and a round-trip test of the registry with a remote `:dir` and `:version 1`.

## 7. Documentation and integration

- [x] 7.1 Document remote sessions in `README.md`: requirements of the remote, use with `/ssh:host:/path`, `~/.ssh/config` aliases, "MUERTA (conexión)" and limitations (no multi-hop, no persistence after a cut). Verification: the documented commands match the real names of the functions and variables.
- [x] 7.2 Optional `:ssh` test against a real host defined by `CLAUDE_MANAGER_TEST_SSH_HOST`: preflight and event delivery, running the generated hook command over the real forwarded socket (without launching `claude`; that stays in 7.3). Verification: `make test` skips it without the variable, and with `CLAUDE_MANAGER_TEST_SSH_HOST=mac` it passes.
- [x] 7.3 Manual test against `mac` with real `claude`: create, prompt, permission, Stop, title, `k` (no processes or socket on the Mac afterwards), network cut, `R` with the previous process alive, and create with the keychain locked. Verification: result recorded in this file with the date, the `claude` versions and the `sha256sum` of the Mac's `~/.claude/settings.json` before and after.
- [x] 7.4 `make compile` without warnings, `make lint` clean and `make test` green inside `guix shell --pure -m manifest.scm`. Verification: output of the three commands.

## Workflow follow-up

- Open the PR from `feat/add-remote-sessions` to `dev` in English.
- Archive the change after the review and sync `openspec/specs/remote-sessions/spec.md`.
