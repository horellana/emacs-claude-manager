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
