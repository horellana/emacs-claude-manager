# Tasks

## 1. Discard the agents' events

- [x] 1.1 Extend the filter of `bin/claude-manager-hook` with the two-signal rule (decision 1), in the same read as the fork one. Verify with tests of the script, locally and with the remote form: an agent (`template` `claude` or with another name, without `interactiveLineage` or with `false`) sends nothing; the following do send: `bg` with and without `interactiveLineage`, another `template` with `interactiveLineage` `true`, and `template` absent, empty or not a string; forks are still discarded.
- [x] 1.2 Verify with a test on the channel that, after an agent's event, the row keeps its state and its conversation, and that a later event from the session updates it.

## 2. Documentation and verification

- [x] 2.1 In `README.md`, remove the limitation about agents launched from the view, extend the one about the internal file and say that an agent opened in the row's terminal does not update it.
- [x] 2.2 Run `nice -n 20 make compile`, `lint` and `test` inside `guix shell --pure -m manifest.scm` and verify that they pass without warnings.
- [x] 2.3 Manual test with throwaway sessions, one local and one on `mac`: `←`, launch an agent and another one with `@Explore`, and check that the row does not change, nor does its name with the agent open in the terminal (the terminal title does not go through the hook); go back, send a message, `/clear` and `/branch`, and check that the row follows them; close and resume, which opens the session; `/background` with a message, which is resumed in the copy; `/fork`, which still does not change the row. Also note the fields of a `/background` copy, the Claude Code version and the result.
  - Result (2026-12-23, Claude Code 2.1.355 locally and 2.1.357 on `mac`): passes on both machines, except for the row's name. The agents, with and without `@Explore`, and one opened in the terminal did not send any event to the row; message, `/clear` and `/branch` updated it; resume opened the session, and after `/background`, the copy; `/fork` did not change it.
  - Fields: agents, `template` `claude` and without `interactiveLineage`; `/background` copy, `bg` and `true`, so its events are sent.
  - The automatic name does change while the agent view or an agent is open in the terminal, because it comes from the terminal title and not from the events. It comes back on returning to the session. It is documented in `README.md`.
