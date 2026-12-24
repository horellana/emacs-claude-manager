# Tasks

## 1. Discard the forks' events

- [x] 1.1 In `bin/claude-manager-hook`, exit with 0 and without writing anything if `$CLAUDE_JOB_DIR/state.json` has a `forkParentSessionId` (decision 1). Verify with tests of the script, locally and with the remote form: with the key nothing arrives; without the variable, with it empty, without the file, with JSON that is unreadable or not an object, or without the key (also `null` or empty), the event arrives; and with a path with spaces it works the same.
- [x] 1.2 Remove `CLAUDE_JOB_DIR` from the environment of the terminal process in `claude-manager-host-eat.el` (decision 2), without changing the Emacs environment. Verify with a test that defines it in Emacs and checks that the launched process does not receive it and keeps the others.
- [x] 1.3 Verify with a test that an event with another `session_id` still changes the saved conversation, if one does not already exist. Covered by earlier tests in `claude-manager-events-test.el`.

## 2. Documentation and verification

- [x] 2.1 Explain in `README.md` that `/fork` forks do not change the row, and what to do with sessions opened before updating.
- [x] 2.2 Run `nice -n 20 make compile`, `lint` and `test` inside `guix shell --pure -m manifest.scm` and verify that they pass without warnings.
- [x] 2.3 Manual test with throwaway sessions, one local and one on `mac`: `/fork` with a message does not change state, title or conversation, and on resume the original opens; after `←` and `esc` the row follows the messages and `/clear`; `/background` with a message is resumed in the copy; `/branch` still updates the conversation. Note the Claude Code version and the result.
  - First design (2026-12-23, discard every event with `CLAUDE_JOB_DIR`): `/fork`, `/clear`, `/branch` and `/background` passed locally and on `mac`, but the review found that the row froze after `←`. Decision 1 was changed and the test is repeated.
  - Result with the new rule (2026-12-23, Claude Code 2.1.355 locally and 2.1.357 on `mac`, isolated Emacs with the `CLAUDE_JOB_DIR` of a simulated fork): **passes** in both sessions. `/fork` sends nothing and `R` resumes the original. After `←` and going back, messages, `/clear` and `/branch` still update the row. `/background` with a message is resumed in the copy. After this test the 2 s limit and the comparison of the `jq` output were added, checked with the automated tests.
