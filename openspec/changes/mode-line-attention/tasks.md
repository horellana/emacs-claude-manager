# Tasks

## 1. Indicator

- [ ] 1.1 Share the rule of what a session waits for between the panel and the indicator (decision 6). Verify that the existing sorting tests of the panel pass unchanged.
- [ ] 1.2 Create `claude-manager-mode-line-mode` in `claude-manager-mode-line.el` (decisions 1 to 5 and 7) and load it from `claude-manager.el`. Verify with tests every scenario of the spec, and that the mode line is not refreshed if the text does not change.
- [ ] 1.3 Document how to enable it and what each mark means. Verify that the line of configuration in the documentation works as written.

## 2. Verification

- [ ] 2.1 Run `nice -n 20 make compile`, `lint` and `test` inside `guix shell --pure -m manifest.scm` and verify that they pass.
- [ ] 2.2 Take a screenshot of the indicator in a graphical Emacs and verify that the marks and colors are readable.
