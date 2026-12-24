# claude-manager

A magit-style panel that lists the Claude Code sessions launched from Emacs,
sorted by how much they need your attention. With several sessions open, you see
at a glance which one is waiting for a permission, which one finished and which
one is still working.

Claude Code runs unmodified in a terminal inside Emacs (with `eat`), under your
own account. It can also run on another host over SSH (see
[Remote sessions](#remote-sessions)).

![Panel with sessions in different states](docs/screenshots/panel.png)

`?` opens the command menu:

![Panel command menu](docs/screenshots/dispatch.png)

The screenshots use sample sessions; regenerate them with
`docs/screenshots/render.el` (see the comment at the top of the file).

## States

The panel sorts rows from most to least urgent:

| State        | Meaning                                                                  |
|--------------|--------------------------------------------------------------------------|
| `PERMISSION` | Claude is blocked waiting for you to approve or reject a permission.     |
| `DONE`       | Claude finished its turn and you have not looked at the session yet.     |
| `WORKING`    | Claude is processing a prompt or running tools.                          |
| `IDLE`       | Live session with nothing pending (for example, you already saw that it finished). |
| `DEAD`       | The `claude` process no longer exists. It can be resumed.                |

In a remote session, `DEAD (connection)` means that it died because the SSH
connection was lost and not because Claude exited (see
[Remote sessions](#remote-sessions)).

### Operations in progress

Creating, resuming and killing a remote session, and resuming a local session,
do not block Emacs: the command returns instantly and the row shows the step of
the operation instead of the state.

| Step         | Meaning                                                                  |
|--------------|--------------------------------------------------------------------------|
| `STARTING`   | The session is being created.                                            |
| `RESUMING`   | The conversation is being resumed (in a local session, this includes querying `claude agents`). |
| `STOPPING`   | While resuming, the background session is being stopped (and its disappearance awaited), or the orphan process, once confirmed. |
| `CONFIRM`    | The operation is paused waiting for your answer (see below).             |

The step is not a state and is not saved in the registry: if Emacs is closed in
the middle of an operation, the session is still `DEAD` and can be resumed.
When creating, the row appears instantly and disappears if the creation fails.

A paused operation is shown as `CONFIRM` and its row moves up next to
`PERMISSION`. It pauses when your decision is needed: a conversation alive in a
background session, an orphan process on the remote host, or the macOS keychain
locked with no remembered password. The minibuffer never opens on its own, so that
it does not steal your focus while you type in another buffer: a message in the
echo area says what is being asked (`"NAME": QUESTION Press R in the panel to
answer or k to cancel.`).

- `R` on the row asks the question and the operation continues with your answer.
- `k` cancels it with the same rejection message as if you had answered no. In the
  macOS keychain pause, which does not ask a yes or no question, it ends with `The
  keychain of HOST was not unlocked`.
- If you do not answer, the pause expires after 300 s and the operation is
  cancelled with `The confirmation expired; the session was not resumed`. The
  time limit is internal (`claude-manager-core--confirm-timeout`), not a user
  option.
- With `claude-manager-resume-stop-running` set to `t` or `nil` there is no
  pause: the decision is made without asking (see
  [Persistence and resuming](#persistence-and-resuming)).

There is only one operation per session. While one is in progress, `R`, `x`, `r`
and `t` on the row are rejected with `This session already has an operation in
progress` (`R` on a row in `CONFIRM` is the exception: it answers the pause). `k`
cancels the operation without asking for confirmation (`Operation cancelled`); on
a live session without an operation it still asks. `RET` opens the buffer as
always.

An error that arrives after the command returned is shown in the echo area and
stays in the tooltip of the row's state until the next operation on it.

Each row shows state, name, tags, the time since the last state change (`10s`,
`5m`, `2h`, `3d`) and the columns described in [Columns](#columns). Switching to
the buffer of a session in `DONE` moves it to `IDLE`.

A session moves to `DEAD` only when the process ends. Claude's `SessionEnd`
event does not count: `/clear` (and possibly `/resume`) inside a session keep the
row alive.

### Columns

Besides state, name, tags and time, the panel shows:

| Column  | What it shows                                                               |
|---------|-----------------------------------------------------------------------------|
| `Tool`  | The last tool Claude started using in the turn (or the one it is asking permission for). Only in `WORKING` and `PERMISSION`; empty in the other states and between turns. |
| `Sub`   | Number of active subagents. Empty when it is zero.                          |
| `Ctx`   | Percentage of the context window in use (`NN%`), or `—` if unknown.         |
| `WT`    | Git worktrees of the repo under `<repo>/.claude/worktrees/`: `<n> <size>`. Empty if there are none. See below. |
| `Host`  | The host of a remote session; `local` for local ones; `?` if the saved path cannot be understood. |

The tools of the subagents also appear in `Tool`, because that is what the session
is doing at that moment.

The colors of the columns are explained in [Colors](#colors).

`Ctx` is best effort: it is read from the Claude Code transcript at the end of a
turn (`Stop`), from the last token usage of the main thread (input, cache created
and cache read; the synthetic entries Claude writes after an API error are
skipped). If it cannot be read, it keeps the last known value. It is not saved in
the registry, so after restarting Emacs it shows `—` until the next end of turn.
`Tool` and `Sub` are not saved either.

`WT` counts the git worktrees registered under `<repo>/.claude/worktrees/` (where
Claude Code creates its own) that are not marked as `prunable`, and shows
`<n> <size>`: the count and the total disk space they take. The size uses base
1024 (`K`, `M`, `G`, `T`), with one decimal below 10 (`1.2G`) and as an integer
from 10 up (`340M`). The main worktree and those in other paths do not count.

- The value belongs to **the repo**, not the session: all the sessions of the
  same repo on the same host show the same value, so adding up the column
  overcounts.
- A trailing `*` (`3 1.2G*`) marks the session whose directory is inside one of
  those worktrees.
- A trailing `?` (`2 1.2G?`) means that the last computation failed or took more
  than 30 s; the last value is kept. Without a previous value, the cell is just
  `?`.
- `…` appears while it is being computed for the first time.
- It is empty if there are no worktrees, if the directory is not a git repo, if
  the session is `DEAD` or if it has not been computed yet.

It is recomputed when a turn ends (`Stop`), when a subagent ends and when the
session ends, at most once every 60 s per repo; `g` forces the computation. It is
asynchronous and never blocks Emacs. In remote sessions it is computed on the
host over SSH, without TRAMP. It needs `git` 2.31 or later and `du` on the machine
where the repo is; they are optional: without them, `WT` shows `?`. It is not
saved in the registry, so after restarting Emacs it is empty until the next
computation.

The size of the window does not appear in the transcript and changes with the
model, so it is configured:

- `claude-manager-context-windows`: list of `(REGEXP . TOKENS)` pairs. Each
  expression is compared with the requested model (`requestedModel`) and, if there
  is none, with the model; the first match wins. Defaults to
  `(("\\[1m\\]" . 1000000))`.
- `claude-manager-context-window-default`: the window if no expression matches.
  Defaults to `200000`.

```elisp
(setopt claude-manager-context-windows
        '(("\\[1m\\]" . 1000000)))
(setopt claude-manager-context-window-default 200000)
```

If the configured window is not the real one, the percentage is misleading.

### Colors

The colors of the panel encode **how much attention each session needs**, not the
type of data:

- `PERMISSION` is shown as an error and in bold; `DONE`, as a success and in bold.
  In those two rows the name is also in bold.
- `WORKING` has no color, `IDLE` is dimmed, and `DEAD` rows are dimmed
  entirely. `DEAD (connection)` is shown as a warning, because you have to act.
- Secondary data is dimmed and only stands out when it crosses a threshold:
  - `Ctx` as a warning from 70% and as an error from 90%.
  - `Time` as a warning when a session in `PERMISSION` or `DONE` has gone 5
    minutes or more without attention.
  - `?` (in `WT` and `Host`) as a warning; `—`, `…` and `local` dimmed; the `*`
    mark of `WT` in bold.

The faces inherit from standard Emacs faces (`error`, `warning`, `success`,
`shadow`, `bold`, `font-lock-*`) and do not set any color, so they follow the
active theme. The text of the cells does not change: the state, the values and the
marks read the same without color, for example in `emacs -nw` without colors.

To customize them: `M-x customize-group RET claude-manager-faces`,
`M-x customize-face` or `set-face-attribute`. For example, to show `PERMISSION` as
a warning instead of an error, without setting a specific color:

```elisp
(set-face-attribute 'claude-manager-state-needs-permission nil
                    :inherit '(warning bold))
```

The faces, all in the `claude-manager-faces` group:

| Face                                    | Inherits from              | Colors                             |
|-----------------------------------------|----------------------------|------------------------------------|
| `claude-manager-state-needs-permission` | `error`, `bold`            | `PERMISSION` state                 |
| `claude-manager-state-done`             | `success`, `bold`          | `DONE` state                       |
| `claude-manager-state-working`          | `default`                  | `WORKING` state                    |
| `claude-manager-state-idle`             | `shadow`                   | `IDLE` state                       |
| `claude-manager-state-dead`             | `shadow`                   | `DEAD` state                       |
| `claude-manager-state-lost-connection`  | `warning`                  | `DEAD (connection)` state          |
| `claude-manager-name-attention`         | `bold`                     | name in `PERMISSION` and `DONE`    |
| `claude-manager-dead-row`               | `shadow`                   | all the cells of a `DEAD` row      |
| `claude-manager-tags`                   | `font-lock-doc-face`       | `Tags`                             |
| `claude-manager-elapsed`                | `shadow`                   | `Time`                             |
| `claude-manager-elapsed-overdue`        | `warning`                  | `Time` after a long wait           |
| `claude-manager-tool`                   | `font-lock-function-name-face` | `Tool`                         |
| `claude-manager-tool-permission`        | `error`                    | `Tool` in `PERMISSION`             |
| `claude-manager-context-high`           | `warning`                  | `Ctx` from the low threshold       |
| `claude-manager-context-critical`       | `error`                    | `Ctx` from the high threshold      |
| `claude-manager-host-local`             | `shadow`                   | `local`                            |
| `claude-manager-host-remote`            | `font-lock-constant-face`  | remote host                        |
| `claude-manager-worktree-inside`        | `bold`                     | the `*` mark of `WT`               |
| `claude-manager-unknown`                | `warning`                  | `?` in `WT` and `Host`             |
| `claude-manager-empty`                  | `shadow`                   | `—`, `…` and empty cells           |

`Sub` and the value of `WT` have no face.

Two options set when something stands out. They are read on every refresh, so a
change made with `setopt` shows on the next tick:

- `claude-manager-panel-context-thresholds`: a `(LOW . HIGH)` pair of integers,
  the `Ctx` percentage from which it becomes a warning and an error. Defaults to
  `(70 . 90)`.
- `claude-manager-panel-attention-delay`: seconds that a session in `PERMISSION` or
  `DONE` waits before `Time` becomes a warning. Defaults to `300`.

```elisp
(setopt claude-manager-panel-context-thresholds '(50 . 80))
(setopt claude-manager-panel-attention-delay 600)
```

Hovering over the `State`, `Ctx` and `WT` cells shows a tooltip that explains
their value (for example, the percentage of context used, or that the last
computation of `WT` failed).

## Requirements

- Emacs 31.1 or later.
- `eat` (the terminal `claude` runs in) and `transient` (the `?` menu). No other
  Emacs package is needed.
- `jq`, `timeout` and `nc` with Unix socket support (`-U`, for example
  `netcat-openbsd`), used by the hook script. A GNU netcat without `-U` does not
  work. `emacsclient` and `base64` are no longer needed.
- The `claude` CLI, logged in with your own account. It works with the
  subscription; no API key is needed.

For remote sessions, the requirements of the remote host are in
[Remote sessions](#remote-sessions); `ssh` (`claude-manager-ssh-program`) is
local.

Before creating or resuming a local session, the package checks that `claude`,
`jq`, `timeout` and `nc` (with `-U`) are in `exec-path`. If any is missing, the
action is rejected with an error that names the missing ones and nothing is
launched.

## Installation

### With Guix

For development, or to try it without installing anything, the repository's
`manifest.scm` brings together Emacs, `eat`, `transient`, `jq`, `git`,
`coreutils` (`timeout`) and `netcat-openbsd` (`nc -U`). It also includes
`openssh`, which only the remote session tests use:

```sh
guix shell -m manifest.scm
```

Inside that environment, load the package from the repository:

```sh
emacs -Q -L . --eval "(require 'claude-manager)"
```

### With `package-vc-install`

`eat` and `transient` are installed automatically as dependencies (they come from
NonGNU ELPA and ELPA):

```elisp
(package-vc-install "https://github.com/horellana/emacs-claude-manager")
```

Then:

```elisp
(require 'claude-manager)
```

### Breaking change: own backend instead of `claude-code.el`

Sessions used to run through `claude-code.el`; now the package has its own
terminal on top of `eat`, and `claude-code.el` is neither used nor needed. If you
had it installed only for this, you can remove it. These no longer apply in
session buffers:

- The `claude-code.el` commands (send region or file, its `transient` menu, its
  key bindings).
- The `claude-code-repl-face` face.

Buffers are named `*claude-manager:<dir>* <name>` locally and
`*claude-manager:<host>:<dir>* <name>` remotely (the host without user or port),
where `<name>` is the session name (see [Names](#names)). Without a manual name or
a title, the buffer is just `*claude-manager:<dir>*`. If one with that name
already exists, Emacs adds a suffix such as `<2>`. A session that ended on its own
keeps its buffer, so when you resume it the new buffer may have a suffix.

Keys specific to a session buffer; all others reach Claude Code as in a terminal:

| Key     | Action                                                         |
|---------|----------------------------------------------------------------|
| `S-RET` | Insert a newline in Claude's input, without sending it         |
| `C-g`   | Send Esc to Claude (interrupts the turn)                       |

For packagers (for example, of a Guix package): remove
`emacs-claude-code-pinned` from the inputs; `Package-Requires` is now `emacs`,
`transient` and `eat`.

If you configured your own `claude-manager-default-backend-function`, it now also
receives `:label` (the `<host>:<directory>` of remote sessions) in addition to
`:program`.

## Usage

`M-x claude-manager` opens the panel (`*claude-manager*`).

| Key   | Action                                                                  |
|-------|-------------------------------------------------------------------------|
| `RET` | Open the buffer of the row's session                                    |
| `c`   | Create a session in a directory you choose                              |
| `r`   | Rename (empty text removes the manual name)                             |
| `t`   | Edit the tags                                                           |
| `k`   | Kill the process (asks for confirmation) or cancel the operation in progress |
| `x`   | Forget a dead session (asks for confirmation)                           |
| `R`   | Resume a dead session, or answer a row in `CONFIRM`                     |
| `g`   | Refresh                                                                 |
| `n` / `p` | Next / previous row                                                 |
| `?`   | Menu with all the commands                                              |

### Names

The displayed name comes, by priority, from:

1. The one you set by hand with `r`. It is never overwritten.
2. The title Claude Code generates for the conversation.
3. The name of the session's folder.

The title is taken from the terminal title that Claude Code emits, while
processing the session's output (see [Idle output](#idle-output)) and without
extra reads (also in SSH sessions). The leading status mark (`✳`, `◑`…) and the
control and text direction (bidi) characters are removed. The title in the
transcript's `ai-title` entry remains as a fallback. A title that is empty or
equal to the previous one changes nothing.

Claude Code sets the title at the beginning of the conversation and does not
update it if the topic changes later: use `r` for that. If you remove the manual
name (empty text in `r`), the generated title comes back; it is kept even while
there is a manual name.

#### Buffer name

The session buffer follows its name: it is renamed when the name changes (new
title, `r`, removing the manual name, starting or resuming the session), without
affecting the Claude Code process. This way `C-x b` or ibuffer tell sessions
apart, e.g. `*claude-manager:mac:synapse-platform* Lentitud del CI en synapse`. If
you rename it by hand with `M-x rename-buffer`, the next change of the session
name overwrites it.

![Session buffers in ibuffer, each with its title](docs/screenshots/buffers.png)

The name is truncated with `…` to `claude-manager-buffer-name-max-length`
characters (60 by default, not counting the prefix):

```elisp
(setopt claude-manager-buffer-name-max-length 40)
```

The `*claude-manager:<place>*` prefix is kept at the beginning, so a
`display-buffer-alist` regexp on that prefix (e.g.
`"\\*claude-manager:cv-maker\\*"`) keeps working; one that matches the previous
full name exactly (with `$` at the end) no longer does.

### Tags

They are computed only once, when the session is created: the name of the project
root (`project.el`) and, if the session was launched in a subfolder, the name of
that subfolder. Without a project, only the name of the folder. You edit them with
`t`.

### Persistence and resuming

The name, tags and data of each session are saved in
`claude-manager/sessions.eld` inside your Emacs user directory (variable
`claude-manager-registry-file`). The state is not saved: when Emacs restarts, all
sessions appear as `DEAD`. `R` relaunches the conversation (`claude --resume`)
keeping name and tags. `x` removes a dead session from the panel and the file.

If the conversation is still alive in a Claude Code background session (local or
on the remote host), pressing `R` moves the row to `CONFIRM` and pressing `R` on
it again asks `The conversation is still in the background (ID)[ on HOST]. Stop it
and resume it here? `. If you accept, it is stopped with `claude stop` and resumed
in Emacs. If you decline, nothing is launched and the message says how to open it
by hand: `The conversation is still in the background[ on HOST]: open it with
"claude attach ID"`. If the session does not stop within 10 s, nothing is launched
either and you are told with `Could not stop the background session ID[ on HOST]`.
If your `claude` does not support `claude agents`, the session is resumed without
that check.

The fork that `/fork` leaves running in the background does not change the row:
neither its state, nor its title, nor the conversation that `R` resumes, which is
still the original one. Opening it inside that terminal from the agent view does
not change it either. The same goes for an agent launched from the agent view
(`←`): it does not change the state or the conversation, even if you open it
inside its terminal, because the row represents the session it was created with.
The automatic name does follow the terminal: while you have the agent view open,
or an agent in it, the row may show its title. It is restored when you go back to
the session. A `/clear`, or going back from the agent view (`←`) to the same
session, do update the saved conversation.

`/background` moves the conversation to a new one, with another id. When
resuming, the panel follows it: if it is still in the background, it offers to
stop it as above and opens it with what was done there; if it already ended, it
opens it without asking. Once opened, the session is associated with the new one.
If the copy has not had any turn yet, the previous one is resumed, because Claude
Code cannot resume an empty conversation. The previous one is also resumed if you
kept working in it after moving it to the background. For this, an internal entry
of the Claude Code transcript is read, as best effort: if it is missing, the saved
conversation is resumed.

The option `claude-manager-resume-stop-running` (group `claude-manager`, with
`M-x customize-option`) decides what to do with a conversation in the background,
and also with a process that is still alive on the remote host:

- `ask` (default): the operation pauses in `CONFIRM` and asks when you press
  `R` on the row, as described above.
- `t`: stops it without asking. If it does not stop, nothing is launched and you
  get the same error as when accepting the question: `Could not stop the
  background session ID[ on HOST]` for the background session, or `Could not end
  the active conversation on HOST` for the remote host process.
- `nil`: never stops it and shows the rejection message, without pausing.

```elisp
(setopt claude-manager-resume-stop-running t)
```

If the file is corrupt or of an unknown version, the panel starts empty, warns you
and moves the file to `sessions.eld.bad-<date>` without modifying it.

If the file cannot be read (for example, because of permissions), the panel also
starts empty and warns with the cause, but does not move the file. While it cannot
be read, nothing is saved: sessions live only in memory, so as not to overwrite
your registry with an empty one. Fixing the permission is not enough: the registry
is only read again when Emacs restarts.

### Wheel speed

In full-screen sessions, local and remote, each notch of the mouse wheel scrolls
`claude-manager-scroll-speed` lines (3 by default; Claude Code on its own scrolls
1):

```elisp
(setopt claude-manager-scroll-speed 5)
```

It is applied when a session is created or resumed; live ones keep theirs. It
travels in each session's `--settings` as `CLAUDE_CODE_SCROLL_SPEED`, so it
overrides the value you may already have for that variable. With `nil` nothing is
passed and your Claude Code configuration applies. A value that is not a positive
integer counts as `nil`.

### Idle output

To use less CPU, while you are not typing, pasting, clicking or using the wheel in
a session, local or remote, its output is shown at most once every
`claude-manager-idle-output-interval` seconds (0.2 by default). With each input it
is shown immediately again, until one second after the last one. What you will
notice: when you are only watching, Claude's text advances in small jumps.

To change the interval:

```elisp
(setopt claude-manager-idle-output-interval 0.1)
```

To disable it and always show everything immediately:

```elisp
(setopt claude-manager-idle-output-interval nil)
```

The change also applies to sessions that are already open. A value that is not a
number counts as `nil`. If Claude Code asks to track the mouse, moving it over the
session also counts as input.

## Remote sessions

With a directory `/ssh:host:/path` instead of a local one, `claude` runs on that
host over SSH and is shown in an `eat` terminal of your Emacs. The remote host does
not need Emacs or `emacsclient`: hook events come back through a Unix socket that
`ssh -R` forwards to the private event channel of your Emacs (see
[Event channel security](#event-channel-security)), and it only exists while the
session is alive. The panel shows them next to the local ones, with the same
states and the same order.

### Remote host requirements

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

### Using them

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

### Preflight check

Before creating or resuming a remote session, a single asynchronous `ssh` call is
made, capped at 10 s, which checks that the host responds, that the directory
exists, that the programs above are there and that `claude` is logged in. If
something fails, the error names the host and what is missing, nothing is launched
and no new row is left behind. While it lasts, Emacs stays free and the row shows
the step of the operation (see
[Operations in progress](#operations-in-progress)); opening the panel, loading the
registry and receiving events never touch the network.

### macOS keychain

On macOS, `claude` stores its credentials in the keychain, which may be locked
over SSH. If the Mac has a graphical session open, the keychain is already unlocked
and nothing is asked. If not (for example, after a reboot without logging in to the
desktop), the operation pauses in `CONFIRM`; with `R` on the row, Emacs asks in
the minibuffer for the Mac's login password, without showing it, and checks it
before launching anything: if it is wrong, there is an error that names the host
and the session is not created. It is only kept in memory if `password-cache` is
not nil, and then for `password-cache-expiry`; with `password-cache` set to nil it
is asked every time. It is never written to disk and does not appear in the
arguments of any process or in the terminal.

### Connection loss and resuming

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

### Security

While a remote session is alive, the socket forwarded with `ssh -R` is that of this
Emacs's event channel (not the Emacs server, which is no longer used), in
`~/.cache/claude-manager` on the remote host. That channel only accepts one-line
JSON messages and never evaluates anything: a process on the remote host that
reaches it cannot execute code in your Emacs. What it can do, just as locally, is
send fake events (see [Event channel security](#event-channel-security)).

### Claude configuration on the remote

Your `~/.claude/settings.json` is never modified, neither locally nor on the remote
host: the hooks travel in a `--settings` of that session, with the script embedded,
so nothing is installed on the remote. Only the `~/.cache/claude-manager` directory
(0700) and the sockets of live sessions exist there. A `claude` launched by hand on
the host does not appear in the panel.

### Limitations of remote sessions

- No multi-hop or methods other than `ssh` (see above).
- No persistence after a drop: the remote session lives and dies with its SSH
  connection. There is no `tmux` or `dtach`; `R` resumes the conversation, not the
  process.

## How it works

When each session is launched, `claude` is given a `--settings` with hooks specific
to that session. Each hook runs `bin/claude-manager-hook`, which trims the payload
with `jq -c` down to a one-line JSON message and sends it with
`timeout 60 nc -U SOCKET` to this Emacs's event channel. The send runs detached and
does not wait for a response, so Claude never waits for Emacs. The channel
validates the line, queues it, and the work is deferred with timers, so receiving
events does not block Emacs. The state is deduced from those events and from the
death of the process, not from interpreting the text of the terminal.

The absolute paths of `jq`, `timeout` and `nc` that Emacs found are passed to the
script, which uses exactly those binaries even if Claude's `PATH` is different. If
one of those paths disappears later (for example, with `guix gc` of a path that is
not in a profile), that session stops updating: the script does not fall back to
`PATH`.

The time column updates every second while the panel is visible, also when you show
it with `C-x b`.

Your `~/.claude/settings.json` is never modified. Since the hooks travel only in the
sessions launched by the package, sessions from other terminals do not even call
Emacs, and they do not appear in the panel either.

### Event channel security

Events arrive through a Unix socket specific to this Emacs, not through the Emacs
server (`server.el`), which is no longer started or needed:

- The socket lives in `$XDG_RUNTIME_DIR/claude-manager/<16 hex>.sock` (or in
  `/tmp/claude-manager-<uid>/` if there is no `XDG_RUNTIME_DIR`). The directory is
  0700, the socket 0600, and the name is random per Emacs instance. It is opened
  when the first session is created and closed when Emacs exits.
- It only accepts one-line JSON messages (version 1, capped at 16 KiB including the
  newline) and **never evaluates** what it receives. Anything that does not follow
  the format is silently discarded. The `session_id` is validated as a UUID before
  it is saved.
- The transcript path of an event is used only if it is absolute, has a single line
  and ends in `.jsonl`; otherwise the path is ignored and the rest of the event
  applies. Emacs opens a local transcript only if it is a regular file (symbolic
  links are followed), and never treats the path as a remote file name.
- The macOS keychain password is delivered only once per nonce.

Accepted risk: any process of your own user, including the agent itself (it sees
the socket path in its `--settings`), can send fake events for a session whose
identifier it knows. They can change what the panel shows (state, order, title and
other columns) and also the conversation that `R` resumes, by sending another valid
UUID: the conversation of a session legitimately changes with `/clear`, `/branch`
or `/background`, so the channel cannot tell a fake event from a real one. If that
other conversation is running in the background and
`claude-manager-resume-stop-running` is `t`, `R` stops it without asking. A fake
event does not execute code.

## Upgrading from an earlier version

There is no transition version. Sessions, local or remote, that keep running while
you upgrade or reload the package use the previous hook script (`emacsclient`).
That script no longer reaches any server, so they stop reporting their state
completely. `R` rejects a session that is still alive: kill it with `k` and then
resume it with `R`.

Since `claude-manager-scroll-speed` exists, new and resumed sessions scroll 3 lines
per wheel notch instead of 1. To go back to whatever you have configured in Claude
Code, set it to `nil` (see [Wheel speed](#wheel-speed)).

In remote sessions opened before forks were ignored, `/fork` can still change the
row. Restart Emacs so that it loads the new hook and resume them with `R`. A row
that a fork already changed stays that way: `R` opens the fork. All of this also
applies to agents launched from the agent view: earlier remote sessions need the new
hook, and a row that an agent already changed, local or remote, still opens the
agent.

Sessions opened before `claude-manager-idle-output-interval` existed keep showing
every output immediately until you resume them: kill them with `k` and resume them
with `R` (see [Idle output](#idle-output)).

The interface is now entirely in English, and there is no language option. If some
of your configuration matches the visible text (for example, a hook that searches
the panel for `PERMISO`, or code that sorts by the column named `Estado`), it must
use the new text. Saved sessions are not affected, because the registry does not
store labels.

| Before                                                 | Now                                             |
|--------------------------------------------------------|-------------------------------------------------|
| `PERMISO`, `TERMINÓ`, `TRABAJANDO`, `ESPERA`, `MUERTA` | `PERMISSION`, `DONE`, `WORKING`, `IDLE`, `DEAD` |
| `MUERTA (conexión)`                                    | `DEAD (connection)`                             |
| `INICIANDO`, `RETOMANDO`, `DETENIENDO`, `CONFIRMAR`    | `STARTING`, `RESUMING`, `STOPPING`, `CONFIRM`   |
| `Estado`, `Nombre`, `Tiempo`, `Herr.`                  | `State`, `Name`, `Time`, `Tool`                 |

## Limitations

- Only sessions launched from Emacs with this package are shown (not tmux or other
  terminals). Remote sessions also have their own limitations (see
  [Remote sessions](#remote-sessions)).
- The automatic title depends on internal, undocumented Claude Code formats (the
  terminal title and the transcript's `ai-title` entry). It is best effort: if they
  fail, the name of the folder is used. The title is set at the beginning of the
  conversation and does not follow topic changes; use `r`.
- Recognizing a `/fork` fork or an agent launched from the agent view depends on an
  internal Claude Code file. If the field for forks or one of the two for agents
  changes, those events may change the row again. If both agent fields changed at
  once, the row could stop updating after `←`; this is fixed by killing the session
  with `k` and resuming it with `R`.
- Sessions launched before upgrading do not report state until they are killed with
  `k` and resumed with `R` (see
  [Upgrading from an earlier version](#upgrading-from-an-earlier-version)).
- An event that waits more than 60 s for a busy Emacs to handle it is lost. The next
  event corrects the state.
- Two events very close together can arrive out of order, because each one travels in
  its own detached `nc`. For example, a late `PostToolUse` after `Stop` would leave
  the row in `WORKING` until the next event.
- After `/clear`, if Emacs dies before the next prompt, `R` resumes the previous
  conversation.
- There are no notifications (sound, desktop) when a session changes state.
- Several Emacs sharing the same registry are not supported: the last one to write
  wins.

## Development

```sh
guix shell --pure -m manifest.scm -- make -j4 test    # everything except benchmarks, in parallel
guix shell --pure -m manifest.scm -- make test-serial # the same in a single Emacs (for debugging)
guix shell --pure -m manifest.scm -- make test-unit   # no integration, slow or bench tests
guix shell --pure -m manifest.scm -- make test-bench  # measurements only
guix shell --pure -m manifest.scm -- make compile     # byte-compile with warnings as errors
```

`make test` launches one Emacs per `test/*-test.el` file; with `-jN` they run in
parallel. Each file writes its log to `test/.logs/<file>.log` and at the end they
are joined in `test/.logs/all.log`. If a file fails, the others still run and
`make test` ends with an error. `make test-serial` is the old way of running them,
all the tests in a single process.

The tests never run the real `claude`: they use a fake backend and a fake `claude`,
so they do not consume the subscription. Remote sessions are tested with a fake
`ssh` (`test/bin/ssh-stub`), which needs `netcat-openbsd` and `openssh`, already
included in `manifest.scm`.

There is also an optional test against a real SSH host, which checks the preflight
check and the delivery of events through the forwarded socket (without launching
`claude`). It is skipped unless you define `CLAUDE_MANAGER_TEST_SSH_HOST`; the host
must accept `ssh -o BatchMode=yes` with your keys and have the remote programs:

```sh
CLAUDE_MANAGER_TEST_SSH_HOST=mac guix shell --pure -m manifest.scm -- make test
```

### Writing tests

- `:slow` marks only the five tests that measure a real production timeout
  (resuming, stop script, remote cleanup, preflight check and remote title). The
  rest use short values with `let`: the timing variables are internal `defvar`s that
  the tests shorten this way. A test checks the relations between the default
  values, so do not change one without going through it.
- `claude-manager-test-with-clock` installs a fake clock and also a fake timer
  queue. Production one-shot timers must go through `claude-manager-run-at`,
  `claude-manager-cancel-timer` and `claude-manager-timer-pending-p`. Tests advance
  time with `claude-manager-test-advance-clock`.
  `claude-manager-test-with-real-timers` is reserved for the tests that measure a
  real timeout or a timer gap (`:slow`, `:ssh` and the pipeline responsiveness one)
  and for those of the macro itself.
- `claude-manager-create` and `claude-manager-resume` finish through CALLBACK: a test
  that needs the launched session uses `claude-manager-test-launched`, which waits for
  the operation and fails if it does not end in `ok`. A static test rejects using the
  return value as a session.
- Another static test forbids, in production, the calls that block Emacs
  (`sleep-for`, `sit-for`, `accept-process-output`, `call-process`, `process-file`,
  `shell-command`…) and minibuffer prompts outside the user's commands.
- A test file does not `require` another one. Shared code goes in
  `test/*-helper.el`; a test checks this.

### Performance

The benchmark in `bench/` compares how much the package costs in two versions of the
code: it opens a PGTK Emacs in a compositor without a screen (`weston`), animates the
terminals with a fake program and measures. It only works on Linux.

It only loads the session terminal: it does not detect regressions in the panel, the
hooks or the helper processes. As for events, the weekly workflow measures only their
delivery.

```sh
guix shell --pure -m bench/manifest.scm -- make bench REF=origin/main
```

It compares your working tree, including what is not in a commit, against `REF`
(`origin/main` by default). It does not open windows on your desktop. The first time,
Guix compiles Emacs with `bench/pgtk-damage.patch`, which takes more than half an hour.
After that, each comparison with its 6 rounds takes about 10 minutes. It is best not to
use the machine much while it measures.

To shorten it, in exchange for a less reliable result, pass options in `BENCH_ARGS`:
`--rounds N` (fewer rounds) and `--scenario NAME` (only that scenario; it can be
repeated):

```sh
guix shell --pure -m bench/manifest.scm -- \
  make bench BENCH_ARGS='--rounds 3 --scenario visible --scenario "4, 1 visible"'
```

#### Reading the table

| Scenario       | What it measures                                                |
|----------------|-----------------------------------------------------------------|
| `visible`      | CPU with one visible terminal, animated 20 times per second     |
| `4, 1 visible` | CPU with four animated terminals and one in view                |
| `hidden 5000`  | CPU with one hidden terminal and 5000 lines of history          |
| `still`        | CPU with a terminal that does not change                        |
| `echo idle`    | Milliseconds until the echo of a key pressed after idling shows |
| `echo typing`  | The same while typing continuously                              |

The CPU is that of Emacs, as a percentage of one core. In every scenario, more is
worse: a positive `difference` means that your tree costs more.

- `base` and `new`: the median of the rounds of `REF` and of your tree.
- `difference`: each round measures both versions; it is the median of `new` minus
  `base` in each round.
- `min` and `max`: the smallest and the largest difference in a round.
- `reads/s` and `draws/s`: how many times per second Emacs read the output of the
  terminals and `eat` redrew them, in your tree. They are not measured in the echo
  scenarios.
- `result`: `worse` if the difference reaches the margin: 1 point of CPU (0.5 in
  `still`) or 1 ms of echo.

The margins come from the noise measured in CI. A laptop is noisier: before believing
a `worse`, also look at `min` and `max`. The numbers of two machines are not
comparable with each other.

A slowdown is only marked in the table; `make bench` ends successfully. If it fails
with `broken benchmark`, it could not measure (for example, the code does not compile or
there were too many invalid rounds): it says nothing about performance.

`possible regression` (`make` shows `Error 4`) is something else: the invalid rounds
failed only in the new version. Usually the code is so slow that it cannot be measured;
it is not a broken benchmark.

#### Finding the commit of a regression

```sh
guix shell --pure -m bench/manifest.scm -- make bench-bisect GOOD=abc1234 BAD=HEAD
```

`GOOD` is a commit without the regression and `BAD` (`HEAD` by default) a descendant of
it that has it. It only looks at commits, not at uncommitted changes. It works in a
temporary clone, so it does not touch your repository. It accepts
`BENCH_ARGS='--rounds N'`.

First it compares `GOOD` with `BAD` and picks the scenario that got worse the most. Then
it uses `git bisect` over the commits that change any `.el` in the root, measuring only
that scenario; with 20 commits that is about 5 steps. A commit is bad if it loses at
least half of what `BAD` lost. In CI, searching among 7 commits took 6 min 20 s, about
90 s per step; with 20, counting the final check, it would be about 9 minutes. Locally
you have to add the first full comparison: allow about 20 minutes in total (this is an
estimate). The result can be:

- **Culprit commit**: against its parent, the loss is confirmed. A merge has to confirm
  it against all its parents.
- **Suspect commit**: the search reaches it, but the comparison with its parent does not
  confirm it or could not be done. Measure it again before acting.
- **No single commit: these candidates are left**: some commits cannot be measured and a
  list is left.
- **Inconclusive result**: no commit gets to lose half; it may be noise.

It can also answer **No regression**, **No changes in the sources** or **Search
aborted** (the benchmark is broken, or the new version cannot be measured: possible
regression).

#### Benchmark tests

The pull request CI does not run them: run them when you touch `bench/`.
`make bench-test` takes around a minute and a half.

```sh
guix shell --pure -m bench/manifest.scm -- make bench-test             # without measuring
guix shell --pure -m bench/manifest.scm -- make bench-test-integration # with weston and Emacs
```

### Continuous integration

GitHub Actions (`.github/workflows/ci.yml`) runs on every pull request to `dev` and
`main`, and by hand with `workflow_dispatch`. There is one job per supported Emacs
version; today only `test (31.1)`, the minimum in `Package-Requires`, with recent `eat`
and `transient` from ELPA.

Emacs is installed with `purcell/setup-emacs`, the tools (`jq`, `netcat-openbsd`,
`openssh-client`, `bsdutils`, `perl`) with `apt`, and `eat` from NonGNU ELPA. CI does not
use Guix, so its dependencies may diverge from `manifest.scm`.

Each job checks that it is not running as root and runs `make compile`, `make lint` and
`make -j4 test`. Then `.github/scripts/check-skips` reads `test/.logs/all.log` and fails
if any skipped test is not listed in `.github/ci-allowed-skips`, or if the same test name
appears twice. Today that file allows only the test against a real SSH host and T28
(coexistence with `claude-code.el`), which cannot run in CI.

A prior job, `changes`, looks at which files the PR changes with
`.github/scripts/ci-changes`. If the PR only touches `openspec/`, `test (31.1)` skips all
its steps and ends green, without running the suite: the job still exists so that the
required check reports. When the PR touches `openspec/`, the `openspec` job installs the
CLI (`@fission-ai/openspec`, version pinned in the workflow) and runs
`openspec validate --all --strict`. Any other file, including `README.md` or the workflow
itself, makes the suite run; `workflow_dispatch` always runs everything.

To allow a new skip, add the exact name of the test to `.github/ci-allowed-skips` (one
per line; blank lines and those starting with `#` are ignored) and justify it in the PR.

To reproduce it locally:

```sh
guix shell --pure -m manifest.scm -- make -j4 test \
  && .github/scripts/check-skips test/.logs/all.log .github/ci-allowed-skips
```

The name `test (31.1)` is used by branch protection: renaming the job or changing the
matrix breaks it.

#### Weekly performance

`.github/workflows/bench.yml` runs the [performance benchmark](#performance) on Mondays
on `main`, and by hand. It does not run on pull requests and does not block merges. It
publishes the table and the result in the run summary. Without a regression it takes
about 10 minutes.

It compares with the commit of the last run on `main` that ended successfully. If no
`.el` in the root has changed since then, it ends successfully without measuring. If
there is a regression, it looks for the commit that introduced it and fails. It also
fails if the benchmark is broken or if event delivery takes 50 ms or more at p99.

If it fails, look at the summary:

- **There is a regression**: fix or revert the commit it points to. The base does not
  advance, so it will keep failing until it is fixed. Each run looks for a single commit:
  if there were several, the next run points to another one.
- **Possible regression: the new version cannot be measured**: it does not look for the
  commit, because the others could not be measured either. Check the job log and the
  changes in the `.el` files since the base, and fix or revert the one that causes it.
- **Broken benchmark**: it says nothing about performance; check the job log. If it
  happens every week, an internal function of `claude-manager-host-eat` used by
  `bench/bench.el` may have changed so that the base can no longer be measured: adapt the
  benchmark and set a new base by hand (below).
- **No previous base** (the first time), **you want to accept a slowdown** or **set a new
  base**: launch the workflow by hand on `main` with its current commit as the base. It
  measures nothing, ends successfully and that commit becomes the base:

  ```sh
  git fetch
  gh workflow run bench.yml --ref main -f base="$(git rev-parse origin/main)"
  ```

Any manual run on `main` that ends successfully moves the base, whatever base you gave
it.

Before a delicate step to production, launch it on `dev` (also from Actions, "Run
workflow"). It does not move the base:

```sh
git fetch
gh workflow run bench.yml --ref dev -f base="$(git merge-base origin/main origin/dev)"
```

GitHub disables the crons of a public repository after 60 days without activity; they are
re-enabled by hand in the Actions tab.

## Manual test (walking skeleton)

Check with a real `claude` that the hooks reach Emacs and that your global configuration
stays intact:

1. Note the hash of your configuration:

   ```sh
   sha256sum ~/.claude/settings.json
   ```

2. In Emacs: `M-x claude-manager`, `c`, choose a directory. The session opens.
3. Type `hello` and send it. In the panel, the row moves to `WORKING` and, when the
   turn ends, to `DONE` (or to `IDLE` if you are viewing its buffer). Claude must
   not notice any wait because of Emacs.
4. Repeat `sha256sum ~/.claude/settings.json`: the hash must be identical to the one in
   step 1.

## License

Copyright (C) 2026 Hector Orellana

claude-manager is free software: you can redistribute it and/or modify it under the terms
of the GNU General Public License, version 3 or (at your option) any later version. See
[LICENSE](LICENSE).

`bench/pgtk-damage.patch` is a patch to GNU Emacs and keeps the license of Emacs (GPL 3 or
later).
