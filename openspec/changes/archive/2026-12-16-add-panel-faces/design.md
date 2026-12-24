# Design

## Context

- `claude-manager-panel--entries` builds each row as a vector of plain strings. The panel refreshes every second while it is visible.
- `tabulated-list-print-col` truncates with `truncate-string-to-width`, which keeps the text properties, and inserts the label as is. So a `propertize` on the cell arrives intact in the buffer, without touching the printing.
- The WT cell is assembled by `claude-manager-worktrees-format-cell`. The final text mixes the value with the `*` and `?` marks, or is `…`.
- The current tests compare cells with `equal` or `string=`, which ignore text properties.
- Today there is no `defface` in the package.

## Goals / Non-Goals

**Goals:**
- That the color adapts to any theme, because it only uses inheritance from standard faces.
- That the faces and the rules are testable without depending on the theme: the tests look at which face each cell carries, not which color it has.

**Non-Goals:**
- Changing the text, the width or the order of the columns.
- Coloring the header, the dispatch or the mode line.

## Decisions

### D1. Faces with inheritance, without fixed colors

Each `defface` has a single spec `((t :inherit X))`, sometimes with `:weight bold`. None sets `:foreground` or `:background`.

| Face | Inherits from | Use |
|---|---|---|
| `claude-manager-state-needs-permission` | `(error bold)` | PERMISO state |
| `claude-manager-state-done` | `(success bold)` | TERMINÓ state |
| `claude-manager-state-working` | `default` | TRABAJANDO state |
| `claude-manager-state-idle` | `shadow` | ESPERA state |
| `claude-manager-state-dead` | `shadow` | MUERTA state |
| `claude-manager-state-lost-connection` | `warning` | MUERTA (conexión) (dead: connection) state |
| `claude-manager-name-attention` | `bold` | name in PERMISO and TERMINÓ |
| `claude-manager-dead-row` | `shadow` | all the cells of a MUERTA |
| `claude-manager-tags` | `font-lock-doc-face` | Tags |
| `claude-manager-elapsed` | `shadow` | Tiempo |
| `claude-manager-elapsed-overdue` | `warning` | Tiempo in a long wait |
| `claude-manager-tool` | `font-lock-function-name-face` | Herr. |
| `claude-manager-tool-permission` | `error` | Herr. in PERMISO |
| `claude-manager-context-high` | `warning` | Ctx ≥ low threshold |
| `claude-manager-context-critical` | `error` | Ctx ≥ high threshold |
| `claude-manager-host-local` | `shadow` | `local` |
| `claude-manager-host-remote` | `font-lock-constant-face` | remote host |
| `claude-manager-worktree-inside` | `bold` | the `*` mark of WT |
| `claude-manager-unknown` | `warning` | `?` of WT and of Host |
| `claude-manager-empty` | `shadow` | `—`, `…` and empty cells |

Sub and the value of WT have no face, like TRABAJANDO, so that what stands out is little.

- **Why inheritance:** that is how `ibuffer`, `vc-dir` and `package` do it, and it is what lets the themes (modus, for example) define the color.
- **Alternative rejected:** specs by `(background dark/light)` with fixed colors, like `proced`. It does not follow the theme and forces choosing colors by hand.
- **Names:** without the `-face` suffix, as the Elisp manual asks.
- **Group:** `(defgroup claude-manager-faces nil … :group 'claude-manager :group 'faces)`.
- **`:version`:** not used in the `defface`s; the package is not in Emacs.

### D2. `face` instead of `font-lock-face`

The cells are marked with the `face` property.

- **Why:** `font-lock-face` only works if `font-lock-mode` is active in the buffer, and `tabulated-list-mode` does not guarantee it.
- **Interaction with `hl-line-mode`:** its overlay only sets the background, so it does not cover the foreground color.

### D3. A pure function decides the face of each cell

A function receives the session and the current time, and returns the face of each column. Priority:

1. MUERTA row: `claude-manager-dead-row` on all the cells, except the state of a MUERTA (conexión). The state of a normal MUERTA carries the list `(claude-manager-state-dead claude-manager-dead-row)`, so that customizing `state-dead` still has an effect.
2. Special values: `—`, `…` and empty go in `empty`; `?` goes in `unknown`.
3. Column rule: threshold, state or host.

`claude-manager-panel--entries` only applies `propertize` with the result.

- **Why:** it is tested without a buffer or theme, and each rule is one case of the table.
- **Cost:** one `propertize` per cell and row on each tick is negligible compared with the redisplay `tabulated-list-print` already does.

### D4. WT by parts

The WT cell is assembled by concatenating parts with their face:

- the value;
- `*` with `claude-manager-worktree-inside`;
- `?` with `claude-manager-unknown`.

`claude-manager-worktrees-format-cell` keeps its signature and its text, and returns the string with the faces of its parts and its `help-echo` already applied. The branches of `claude-manager-worktrees-cell` that do not go through it (`…` and `?` without a value) also return strings with a face.

- **Why:** the `*` and the `?` are distinct marks within the same cell. Coloring the whole cell would mix their meanings.

### D5. Thresholds as `defcustom`

- `claude-manager-panel-context-thresholds`: a cons `(LOW . HIGH)`, by default `(70 . 90)`. The `:type` validates two integers.
- `claude-manager-panel-attention-delay`: seconds, by default 300.

Both are read on each refresh, so a change with `setopt` is seen at the next tick.

- **Alternative rejected:** fixed thresholds. The reasonable percentages change with 1M context windows.

### D6. Tooltips with `help-echo`

`help-echo` is one string per cell, built in the same step as the face. It is applied only on Estado, Ctx and WT, which are the cells whose value does not explain itself.

- **Why:** `tabulated-list-print-col` already respects a `help-echo` present in the label.

### D7. Screenshots with a native theme

`docs/screenshots/render.el` loads `modus-vivendi` before drawing the panel.

- **Why:** it comes with Emacs, respects the semantic faces and is high contrast.
- **Alternative rejected:** `emacs -Q` without a theme. It shows few colors and the README would not reflect the change.

## Risks / Trade-offs

- [A theme does not define `success` or `font-lock-doc-face` with a color] → The default face appears. The bold and the text still mark the urgency.
- [Too much color distracts] → There are only two strong colors (error and success) and they appear in the rows that ask for attention. The rest is dimmed or without color.
- [Tests that compare with `equal-including-properties`] → Today there are none. The new face tests use `get-text-property`.
- [A user sets a color on a face with `custom-set-faces`] → It is expected. The "faces without fixed colors" scenario verifies only the package defaults.

## Migration Plan

There is no migration: the faces are new and the text does not change. To go back it is enough to revert the commit.
