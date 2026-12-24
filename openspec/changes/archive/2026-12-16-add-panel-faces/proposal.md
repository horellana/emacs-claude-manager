# Proposal

## Why

All the panel cells are plain text. To know which session needs you, you have to read the Estado (state) column row by row, and the secondary data (Herr. (tool), Sub, Ctx, WT, Host) weigh visually the same as what is urgent. With several sessions open, a PERMISO or an almost full context go unnoticed.

## What Changes

- The panel uses colors that encode **how much attention each session needs**, not the type of data:
  - PERMISO stands out as an error and TERMINÓ as a success, both in bold, and the name of those rows is in bold;
  - TRABAJANDO stays without color, ESPERA dimmed and the MUERTA rows dimmed entirely;
  - MUERTA (conexión) (dead: connection) shows the state as a warning, because action is required.
- The secondary data are dimmed and only stand out when crossing a threshold:
  - Ctx as a warning from 70% and as an error from 90%;
  - Tiempo (time) as a warning when a PERMISO or TERMINÓ session has been unattended for 5 minutes or more;
  - `?` of WT and of Host as a warning; `—`, `…` and `local` dimmed.
- Each color is its own face with the name `claude-manager-…`, grouped in `claude-manager-faces` and customizable with `customize-group`, `customize-face` or `set-face-attribute`.
- The faces inherit from standard faces (`error`, `warning`, `success`, `shadow`, `bold`, `font-lock-*`), so they adapt to the user's theme. None sets colors.
- The thresholds of Ctx and of Tiempo are `defcustom`.
- Tooltips (`help-echo`) on Estado, Ctx and WT that explain the cell.
- The README screenshots are regenerated with a native theme so that they show the colors.
- Out of scope:
  - the dispatch (transient), which already uses transient's faces;
  - the table header, which `tabulated-list` draws with `header-line`;
  - the mode line, where the package shows nothing.

## Capabilities

### New Capabilities

None.

### Modified Capabilities

- `session-panel`: new requirement "Panel colors adapted to the theme", which fixes which face each cell carries according to the state and the thresholds, that the faces are customizable and that they set no colors.

## Impact

- `claude-manager-panel.el`: new `defgroup`, `defface` and `defcustom`; the cells of `claude-manager-panel--entries` are built with `propertize`.
- `claude-manager-worktrees.el`: the WT cell needs to distinguish `?`, `…` and the `*` mark to apply the face. The text of the cell does not change.
- New ERT tests for the faces of each cell. The current tests compare text with `equal` or `string=`, which ignore properties, so they remain valid.
- `docs/screenshots/render.el` and the README screenshots.
- README: section on how to customize the colors.
- No new dependencies.
