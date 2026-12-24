# Tasks

## 1. Faces and options (D1, D5)

- [x] 1.1 Define the group `claude-manager-faces` and the faces of the D1 table, each with `:inherit` of a standard face and without `:foreground` or `:background`. Verify with an ERT test that goes over all the faces of the group (`custom-group-members`): each one has inheritance and none sets colors in its default spec.
- [x] 1.2 Define `claude-manager-panel-context-thresholds` `(70 . 90)` and `claude-manager-panel-attention-delay` 300, with a `:type` that validates. Verify with a test that the default values are those and that `customize-group` shows both in the `claude-manager` group.
- [x] 1.3 Document in the README the section "Colors": how to customize with `M-x customize-group RET claude-manager-faces`, the list of faces and the two thresholds. Verify that the README names match the `defface` and `defcustom`.

## 2. Face rules per cell (D3)

- [x] 2.1 Implement the pure function that returns the face of each column for a session and a time. Verify with unit tests per scenario of the spec:
  - each state uses its face (PERMISO, TERMINÓ, TRABAJANDO, ESPERA, MUERTA, MUERTA (conexión) (dead: connection));
  - the name has `name-attention` only in PERMISO and TERMINÓ;
  - a MUERTA row carries `dead-row` on all the cells, except the state of a MUERTA (conexión);
  - Herr. uses `tool`, or `tool-permission` in PERMISO;
  - Host `local`, remote and `?`;
  - `—`, `…` and empty cells use `empty`.
- [x] 2.2 Implement the Ctx thresholds and the long wait of Tiempo. Verify with tests at the edges, using the injectable clock:
  - Ctx 69/70/89/90 with the default thresholds, and 60 with thresholds `(50 . 80)`;
  - Tiempo in PERMISO at 299/300 s, in TERMINÓ at 300 s and in TRABAJANDO at 1200 s;
  - a change of the `defcustom` applies at the next computation without reloading.

## 3. Panel (D2, D4, D6)

- [x] 3.1 Apply the faces in `claude-manager-panel--entries` with `propertize` and the `face` property. Verify with tests that, for a registry with sessions in each state, `get-text-property 0 'face` of each cell matches the rule.
- [x] 3.2 Apply the faces by parts in the WT cell: value, `*` in `worktree-inside`, `?` in `unknown` and `…` in `empty`. Verify with tests on `2 625M`, `2 625M*`, `2 625M?`, `2 625M*?`, `?`, `…` and empty, looking at the face at the position of each mark.
- [x] 3.3 Add the `help-echo` of Estado, Ctx and WT. Verify with tests:
  - the Ctx text mentions the percentage of context used;
  - the WT one with `?` says that the last computation failed;
  - the WT one with `*` says that the session is inside a worktree.
- [x] 3.4 Verify that the text does not change: a test compares with `substring-no-properties` the rows of a test registry against the text expected before the change. Also, the existing suite of the panel and the worktrees must pass without modifying any test.
- [x] 3.5 Verify in the real buffer that the faces survive printing: a test opens the panel, prints with `tabulated-list-print`, including a cell truncated by width, and reads the face in the buffer.

## 4. Screenshots and integrated verification (D7)

- [x] 4.1 Make `docs/screenshots/render.el` load `modus-vivendi` and regenerate `docs/screenshots/panel.png` and `dispatch.png` under Xvfb. Verify by eye that PERMISO is seen in red and bold, TERMINÓ in green, the MUERTA row dimmed and high Ctx as a warning.
- [x] 4.2 Run `make clean`, `make compile`, `make lint` and `make test` without warnings or unexpected failures, and `check-skips` with `.github/ci-allowed-skips`.
- [x] 4.3 Manual test: open the panel with real sessions and verify that
  - the colors follow the theme when switching between `modus-operandi` and `modus-vivendi`;
  - `customize-face` on the PERMISO face is seen at the next refresh;
  - the panel is readable in `emacs -nw`.

## Workflow follow-up

- Open the PR to `dev` with the new screenshots and, after the merge, the PR from `dev` to `main`.
- Archive the change when the review and the manual test are done.
