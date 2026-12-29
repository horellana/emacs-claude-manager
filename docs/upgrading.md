# Upgrading from an earlier version

There is no transition version. Sessions, local or remote, that keep running while
you upgrade or reload the package use the previous hook script (`emacsclient`).
That script no longer reaches any server, so they stop reporting their state
completely. `R` rejects a session that is still alive: kill it with `k` and then
resume it with `R`.

Since `claude-manager-scroll-speed` exists, new and resumed sessions scroll 3 lines
per wheel notch instead of 1. To go back to whatever you have configured in Claude
Code, set it to `nil` (see [Wheel speed](usage.md#wheel-speed)).

In remote sessions opened before forks were ignored, `/fork` can still change the
row. Restart Emacs so that it loads the new hook and resume them with `R`. A row
that a fork already changed stays that way: `R` opens the fork. All of this also
applies to agents launched from the agent view: earlier remote sessions need the new
hook, and a row that an agent already changed, local or remote, still opens the
agent.

Sessions opened before `claude-manager-idle-output-interval` existed keep showing
every output immediately until you resume them: kill them with `k` and resume them
with `R` (see [Idle output](usage.md#idle-output)).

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

## Version 0.1.1

`Ctx` now uses the context window that Claude Code (2.1.345 or later) reports, so
`claude-manager-context-windows` and `claude-manager-context-window-default` only
apply when it is not reported. Their defaults changed: the window is now
`1000000` (it was `200000`), and the older models with `200000` are listed (see
[Columns](usage.md#columns)). Values you set yourself are kept; if you set the
list, it replaces the default one, so include the older models you use.

Restart Emacs after upgrading and resume your sessions with `R`. Reloading the
package is not enough: sessions already running, and new remote ones, may keep the
old hook script, which does not send the window, and their `Ctx` uses the options
above.

## Version 0.1.2

Restart Emacs after upgrading and resume your sessions with `R`: the hooks are set
when a session is launched, so sessions already running do not report the forms
and address requests of MCP servers, and the remote ones do not report the work in
the background either.

The state cell can now read `DONE +1` or `IDLE +1` (see
[Work in the background](usage.md#work-in-the-background)). If some of your
configuration matches the whole text `DONE` or `IDLE`, it must accept the mark.

## Version 0.1.3

There is nothing to configure. In remote sessions on a Mac with a locked keychain,
Emacs now types the password in the terminal when macOS asks for it, and the line
`password to unlock default: ` may stay visible at the top (see
[macOS keychain](remote-sessions.md#macos-keychain)).

If you configured your own backend, you can implement
`claude-manager-host-answer-prompt` (`HANDLE REGEXP TEXT SECONDS`): type `TEXT`,
followed by Return, the first time a prompt that matches `REGEXP` appears, and forget
it after `SECONDS`. It is optional: without it, you type the password in the terminal
when macOS asks.

## Version 0.1.5

There is nothing to configure. Restart Emacs after upgrading: buffers left by
sessions resumed with an earlier version are not cleaned up otherwise. Resuming now
erases the previous content of the session buffer, and forgetting a session kills
that buffer (see [Session buffers](usage.md#session-buffers)).

If you configured your own backend, you can implement
`claude-manager-host-last-buffer` (`HANDLE`), which returns the terminal buffer also
when the process has ended, and `claude-manager-host-restart`
(`BACKEND PREVIOUS ID DIR ARGS`), which starts in the buffer of the handle
`PREVIOUS`. Both are optional: without them, every start creates its own buffer.

## Breaking change: own backend instead of `claude-code.el`

Sessions used to run through `claude-code.el`; now the package has its own
terminal on top of `eat`, and `claude-code.el` is neither used nor needed. If you
had it installed only for this, you can remove it. These no longer apply in
session buffers:

- The `claude-code.el` commands (send region or file, its `transient` menu, its
  key bindings).
- The `claude-code-repl-face` face.

For packagers (for example, of a Guix package): remove
`emacs-claude-code-pinned` from the inputs; `Package-Requires` is now `emacs`,
`transient` and `eat`.

If you configured your own `claude-manager-default-backend-function`, it now also
receives `:label` (the `<host>:<directory>` of remote sessions) in addition to
`:program`.
