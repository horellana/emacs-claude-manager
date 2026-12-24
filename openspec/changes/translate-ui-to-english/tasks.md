# Tasks

## 1. Panel

- [ ] 1.1 Update the expected texts of the panel, faces and worktrees tests (state and step labels, column headers, tooltips) to those in design.md, and verify that they fail only because of the text
- [ ] 1.2 Translate the texts of `claude-manager-panel.el` and `claude-manager-worktrees.el`, and the labels named in the docstrings of `claude-manager-panel.el` and `claude-manager-faces.el`; verify that the tests of 1.1 pass
- [ ] 1.3 Update the label tables, the columns and the colors sections of `README.md`; verify that `grep -nE 'PERMISO|TERMINÓ|TRABAJANDO|ESPERA|MUERTA|INICIANDO|RETOMANDO|DETENIENDO|CONFIRMAR|Herr\.|Tiempo|Estado' README.md` finds nothing outside the upgrade section, which lists the old labels (3.2)

## 2. Operations and remote sessions

- [ ] 2.1 Update the expected texts of the core, commands, operations, local operations, remote and pipeline tests (questions, refusals, errors, labels) to those in design.md, and verify that they fail only because of the text
- [ ] 2.2 Translate the texts of `claude-manager-core.el`, `claude-manager-remote.el`, `claude-manager-hooks.el` and `claude-manager-host-eat.el` (including the customization labels), and the labels named in the docstrings of `claude-manager-core.el` and `claude-manager-commands.el`; verify that the tests of 2.1 pass
- [ ] 2.3 Update the messages quoted in `README.md`; verify that each quoted message matches a text in the sources

## 3. Language guard and upgrade notes

- [ ] 3.1 Add the static test that rejects Spanish text in the string literals of the package; verify that it fails when a Spanish label is put back and passes without it
- [ ] 3.2 Add the old and new labels to "Upgrading from an earlier version" in `README.md`; verify that the table matches proposal.md

## 4. Screenshots

- [ ] 4.1 Translate the sample sessions of `docs/screenshots/render.el` and regenerate `panel.png`, `dispatch.png` and `buffers.png` with the command in its header; verify by looking at each image that no Spanish text is left and no column is cut worse than before

## 5. Integration checks

- [ ] 5.1 Run `make compile`, `make lint` and `make -j4 test`, then `.github/scripts/check-skips`; verify that all pass and that no test was removed compared with `dev`
- [ ] 5.2 Run `openspec validate --all --strict`; verify that it passes
- [ ] 5.3 Manual test with a real `claude`: create a session, send a prompt, ask for a permission, kill it and resume it; verify that the panel, tooltips and messages are in English

## Workflow follow-up

- Embed the new screenshots in the pull request description.
- Archive the change after the pull request is approved.
