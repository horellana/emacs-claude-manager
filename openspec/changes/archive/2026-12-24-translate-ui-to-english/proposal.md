# Proposal

## Why

The interface mixes two languages: the menu, the `y-or-n-p` confirmations and some errors are in English, while the state labels, column headers, tooltips and most errors are in Spanish. The documentation and specs are now in English and have to quote Spanish labels to match the program. A single language makes the package usable by anyone and removes that mismatch.

## What Changes

- **BREAKING** (visible text only): the panel labels change.

  | Today | New |
  |---|---|
  | `PERMISO`, `TERMINÓ`, `TRABAJANDO`, `ESPERA`, `MUERTA` | `PERMISSION`, `DONE`, `WORKING`, `IDLE`, `DEAD` |
  | `MUERTA (conexión)` | `DEAD (connection)` |
  | `INICIANDO`, `RETOMANDO`, `DETENIENDO`, `CONFIRMAR` | `STARTING`, `RESUMING`, `STOPPING`, `CONFIRM` |
  | `Estado`, `Nombre`, `Tiempo`, `Herr.` | `State`, `Name`, `Time`, `Tool` |

- Tooltips, minibuffer prompts, echo-area messages, errors and the labels of the customization options are in English.
- The specs call the permission state `PERMISSION`, the label the panel shows. Until now they used both `NECESITA-PERMISO` and `PERMISO` for it.
- The README quotes the new texts, and the panel screenshots are regenerated with sample sessions in English.

No command, key, option, face, state symbol, file format or protocol changes. There is no language option.

## Capabilities

### New Capabilities

None.

### Modified Capabilities

- `session-panel`: new requirement that the interface is in English; the state, operation and column labels change in the requirements that name them.
- `remote-sessions`: the state and operation labels change in the requirements that name them.
- `session-terminal`: the state labels change in the requirements that name them.
- `event-channel`: the state labels change in the requirement that names them.

## Impact

- Code: `claude-manager-panel.el`, `-core.el`, `-remote.el`, `-worktrees.el`, `-hooks.el` and `-host-eat.el` hold the Spanish texts; `-faces.el` and `-commands.el` only name the labels in docstrings.
- Tests: the ones that compare labels or messages, mainly the panel, operations, core, remote and pipeline tests.
- Docs: `README.md`, `docs/screenshots/render.el` and its PNGs.
- Users: configuration that matches the visible text (for example, a hook that searches the panel for `PERMISO`, or code that sorts by the column named `Estado`) must use the new text. Saved sessions are not affected, because the registry does not store labels.
- Out of scope: `bench/`, CI scripts and the Makefile, and the OpenSpec archive. Each has its own later change.
