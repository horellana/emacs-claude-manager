# Usage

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
| `a`   | Go to the next session that needs you (see [Next session that needs you](#next-session-that-needs-you)) |
| `g`   | Refresh                                                                 |
| `n` / `p` | Next / previous row                                                 |
| `?`   | Menu with all the commands                                              |

## States

The panel sorts rows from most to least urgent:

| State        | Meaning                                                                  |
|--------------|--------------------------------------------------------------------------|
| `PERMISSION` | Claude is blocked on a dialog: a permission, or a form or address request of an MCP server. |
| `DONE`       | Claude finished its turn and you have not looked at the session yet.     |
| `WORKING`    | Claude is processing a prompt or running tools, or its turn ended with subagents still running. |
| `IDLE`       | Live session with nothing waiting for you (for example, you already saw that it finished). |
| `DEAD`       | The `claude` process no longer exists. It can be resumed.                |

A session stays in `PERMISSION` while the conversation or any of its subagents is
waiting, even if the others keep working or the turn ends. It goes back to
`WORKING` as soon as Claude Code resumes work, which it announces in the terminal
title (`✳` changes to `◐`).

While the last mark of the title is `✳`, a dialog is open: tools that start, end
or fail, and the answer to a form, do not take the session out of `PERMISSION`.
The end of a turn, of a subagent or of the process, a new prompt and an
interruption still count for whoever was asking. If a dialog closes and the title
does not change, the session can stay in `PERMISSION` until one of those happens.
For a form, only an interruption, the end of the process or a new conversation
count: Claude Code does not say who opened it, so the end of a turn must not hide
the form of a subagent.

A form or an address request of an MCP server puts the session in `PERMISSION`
when it opens, and it goes back to `WORKING` when you accept, decline or close it.

Without a title mark (for example, if the title is disabled), the session goes
back to `WORKING` when the tool that asked ends or the form is answered. Claude
Code does not say which dialog of a conversation an event belongs to, so in this
case the end of one tool can hide the dialog of another.

### Work in the background

A turn can end with work still running, and Claude Code reports what:

- **Subagents or workflows**: they end by themselves and Claude Code then goes on,
  so the session stays in `WORKING`, also if you are looking at it, and the
  mode-line indicator does not count it. The title and `Ctx` are updated as at the
  end of any turn.
- **Anything else**, such as a command (it may be a server that never ends), a
  monitor or a teammate: the session moves to `DONE` or `IDLE` as usual, and the
  state shows how many are running, as in `DONE +1` or `IDLE +1`. The tooltip
  says `1 background task is still running` or `N background tasks are still
  running`. The mark changes neither the order, the colors nor what the indicator
  counts.

With both at once, the row shows `WORKING`, without a number. The number is
replaced at each end of turn that reports it, and cleared when the process ends or
the conversation changes. It is not saved in the registry. Scheduled wake-ups are
not counted. If your Claude Code does not report this, turns end in `DONE` or
`IDLE` as usual.

If the subagents end and Claude Code does not go on, the way out is its report
that it has been idle (`idle_prompt`): a session in `WORKING` then moves to
`DONE`, or to `IDLE` if you are looking at it. Claude Code sends it about 60 s
after finishing, only if you have not typed and no background agent is running;
otherwise the session stays in `WORKING` until the next turn ends. Pressing `Esc`
while only subagents run sends no event.

A background command that you stop by hand sends no event: the mark stays until
the next turn ends.

In a remote session, `DEAD (connection)` means that it died because the SSH
connection was lost and not because Claude exited (see
[Remote sessions](remote-sessions.md)).

## Operations in progress

Creating, resuming and killing a remote session, resuming a local session, and
creating a local one while `nc` is being checked, do not block Emacs: the command
returns instantly and the row shows the step of the operation instead of the
state.

| Step         | Meaning                                                                  |
|--------------|--------------------------------------------------------------------------|
| `STARTING`   | The session is being created.                                            |
| `RESUMING`   | The conversation is being resumed (in a local session, this includes querying `claude agents`). |
| `STOPPING`   | While resuming, the background session is being stopped (and its disappearance awaited), or the orphan process, once confirmed. |
| `CONFIRM`    | The operation is paused waiting for your answer (see below).             |

The step is not a state and is not saved in the registry: if Emacs is closed in
the middle of an operation, the session is still `DEAD` and can be resumed.
When creating, the row appears instantly and disappears if the creation fails.

When you create or resume a local session with an `nc` not checked before, the
package first checks in the background, for at most 5 s, that it supports `-U`
(`k` cancels it). If it does not, or the check gets no answer, the echo area shows
the same error in both cases and nothing is launched: a new row disappears and a
resumed session stays `DEAD`. A definite answer is reused at once while the `nc` file does not change.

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

## Columns

Besides state, name, tags and time, the panel shows:

| Column  | What it shows                                                               |
|---------|-----------------------------------------------------------------------------|
| `Tool`  | The last tool Claude or a subagent started using in the turn, or asked permission for. Only in `WORKING` and `PERMISSION`; empty in the other states and between turns. |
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
skipped), as a share of the model's context window. If it cannot be read, it
keeps the last known value. It is not saved in the registry, so after restarting
Emacs it shows `—` until the next end of turn.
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

The size of the window does not appear in the transcript. It comes from Claude
Code (2.1.345 or later), which reports it in its hook events, and that value
always wins. Only when it is not reported do these options apply:

- `claude-manager-context-windows`: list of `(REGEXP . TOKENS)` pairs. Each
  expression is compared with the requested model (`requestedModel`) and, if there
  is none, with the model; the first match wins. By default, models with `[1m]`
  get `1000000`, and the older ones get `200000`: Claude 3, Haiku 4.5, and Opus
  and Sonnet 4, 4.1 and 4.5.
- `claude-manager-context-window-default`: the window if no expression matches.
  Defaults to `1000000`.

```elisp
;; For a Claude Code that does not report the window.
(with-eval-after-load 'claude-manager
  (add-to-list 'claude-manager-context-windows '("my-model" . 200000)))
(setopt claude-manager-context-window-default 1000000)
```

In that case, if the configured window is not the real one, the percentage is
misleading.

## Colors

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

## Mode-line indicator

The mode line can show how many sessions need you, without opening the panel. It
is off by default:

```elisp
(claude-manager-mode-line-mode 1)
```

![Mode line with three sessions waiting and one finished](screenshots/mode-line.png)

It reads, for example, ` Claude !1 ✓2`:

- `!`: sessions waiting for your answer (`PERMISSION` or `CONFIRM`).
- `✓`: finished sessions you have not looked at yet (`DONE`).

A count of zero is omitted, and when both are zero nothing is shown. The numbers
use the faces of the `PERMISSION` and `DONE` states (see [Colors](#colors)).
Hovering over the text explains what each number means, and `mouse-1` on it opens
the panel.

The indicator lives in `global-mode-string`, so a mode line that does not show
that variable does not show it. If you show that variable in the tab bar
(`tab-bar-format-global`), the numbers appear there too, but the click does not work.

## Next session that needs you

`M-x claude-manager-next-waiting` takes you, from any buffer, to the next session
that needs you; in the panel it is `a`, also listed in the `?` menu. It goes
through the sessions that the mode-line indicator counts, in the order of the
panel: first `PERMISSION` and `CONFIRM`, then `DONE`. It does not need the
indicator to be on.

- It shows the session's terminal in the selected window, as `RET` does in the
  panel. A session in `CONFIRM`, or one without a terminal buffer, opens the panel
  with the cursor on its row; in `CONFIRM`, `R` answers there.
- Repeating it goes through all of them before returning to one already visited.
  A session whose state changed counts as not visited.
- The session you are in (its buffer, or the row under the cursor in the panel) is
  skipped if there is another. In the panel, if the only one is the row under the
  cursor and it has a terminal, it is visited.
- With nothing pending it says `No Claude session needs you`, and if the only one
  is the one you are in, `No other Claude session needs you`. The window does not
  change.

The package sets no global key. To bind one, for example:

```elisp
(keymap-global-set "C-c j" #'claude-manager-next-waiting)
```

## Session buffers

Buffers are named `*claude-manager:<dir>* <name>` locally and
`*claude-manager:<host>:<dir>* <name>` remotely (the host without user or port),
where `<name>` is the session name (see [Names](#names)). Without a manual name or
a title, the buffer is just `*claude-manager:<dir>*`. If one with that name
already exists, Emacs adds a suffix such as `<2>`. A session that ended on its own
keeps its buffer: `RET` on its `DEAD` row shows it, `R` reuses it and erases its
previous content, and `x` kills it. A buffer in which you started another program
or major mode is left alone.

Keys specific to a session buffer; all others reach Claude Code as in a terminal:

| Key     | Action                                                         |
|---------|----------------------------------------------------------------|
| `S-RET` | Insert a newline in Claude's input, without sending it         |
| `C-g`   | Send Esc to Claude (interrupts the turn)                       |

## Names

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

### Buffer name

The session buffer follows its name: it is renamed when the name changes (new
title, `r`, removing the manual name, starting or resuming the session), without
affecting the Claude Code process. This way `C-x b` or ibuffer tell sessions
apart, e.g. `*claude-manager:mac:synapse-platform* Lentitud del CI en synapse`. If
you rename it by hand with `M-x rename-buffer`, the next change of the session
name overwrites it.

![Session buffers in ibuffer, each with its title](screenshots/buffers.png)

The name is truncated with `…` to `claude-manager-buffer-name-max-length`
characters (60 by default, not counting the prefix):

```elisp
(setopt claude-manager-buffer-name-max-length 40)
```

The `*claude-manager:<place>*` prefix is kept at the beginning, so a
`display-buffer-alist` regexp on that prefix (e.g.
`"\\*claude-manager:cv-maker\\*"`) keeps working; one that matches the previous
full name exactly (with `$` at the end) no longer does.

## Tags

They are computed only once, when the session is created: the name of the project
root (`project.el`) and, if the session was launched in a subfolder, the name of
that subfolder. Without a project, only the name of the folder. You edit them with
`t`.

## Persistence and resuming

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

## Wheel speed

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

## Idle output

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
