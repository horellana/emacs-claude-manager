# Tasks

- [x] 1.1 Send and decode the two numbers (decisions 1 to 3). Verify with a captured `Stop` of each kind, with invalid lists and through the generated remote command.
- [x] 1.2 Apply them to the state, and notify every end of turn (decisions 4, 6 and 7). Verify each scenario, also behind PERMISSION, and that title and `Ctx` are updated.
- [x] 1.3 Show the mark and its tooltip (decision 5). Verify that order, colors and indicator do not change.
- [x] 1.4 Update `docs/usage.md`.
- [x] 1.5 Run `make compile`, `lint` and `test` inside `guix shell --pure -m manifest.scm` and verify that they pass.
- [x] 1.6 With a real Claude Code session launched from the package, end a turn with a command and another with a subagent.
