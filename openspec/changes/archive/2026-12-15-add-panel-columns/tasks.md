# Tasks

## 1. Hook payload and events

- [x] 1.1 Extend the `jq` filter of `bin/claude-manager-hook` with `tool_name` and `agent_id`, omitted when null. Verified with a test in `test/claude-manager-hook-script-test.el` that checks that they travel when present and disappear when not.
- [x] 1.2 Add `SubagentStart` and `SubagentStop` to `claude-manager-hooks--events`, without a matcher. Verified with a test in `claude-manager-hooks-test.el` on the `--settings` JSON, and with a state test: neither of the two changes the state (D3).
- [x] 1.3 Parse `tool_name` and `agent_id` in `claude-manager-events--parse` as `:tool-name` and `:agent-id`, only if they are strings. Verified with a test in `claude-manager-events-test.el` that also covers a payload without those fields (D8).

## 2. Tool and subagents in the session

- [x] 2.1 Add the `tool`, `subagents` and `context` fields to `claude-manager-session`, without persisting them. Verified with a test in `claude-manager-registry-test.el`: saving and loading a session with those fields does not write them, and the file is identical to the current one.
- [x] 2.2 Maintain `tool` according to D2. Verified with tests in `claude-manager-events-test.el` for: assigning on PreToolUse, changing tool, keeping it on PermissionRequest and clearing it on UserPromptSubmit, Stop, StopFailure, Interrupt, SessionEnd and the death of the process.
- [x] 2.3 Maintain `subagents` as a set of `agent_id` according to D3: duplicate, Stop without Start, event without `agent_id`, emptying when the process dies and when the Claude id changes. Verified with tests in `claude-manager-events-test.el`.
- [x] 2.4 Redraw also when `tool` or `subagents` change without the state changing, without notifying `claude-manager-session-event-functions` (D4). Verified with a test that counts the redraws and the notifications.

## 3. Context from the transcript

- [x] 3.1 Add to `claude-manager-naming.el` a reader of the last main `usage`: it ignores `isSidechain: true` and returns tokens and model. Verified with tests on fixtures in `test/fixtures/` that cover: trimmed real transcript, only subagent entries, no `usage`, truncated line and missing file.
- [x] 3.2 Add the `defcustom`s `claude-manager-context-windows` and `claude-manager-context-window-default`, and the percentage function (D5 and D6). Verified with tests of rounding, cap at 100, match by `requestedModel` and fallback to `message.model`.
- [x] 3.3 Schedule the read on every Stop/StopFailure also with a manual name. With a manual name the title is ignored; if no usage is obtained, `context` is kept. Verified with tests in `claude-manager-core-test.el`.
- [x] 3.4 Make the remote read parse title and usage from the same `tail` output, with at most one read in flight and the current timeout. Verified with tests in `claude-manager-remote-core-test.el` using the ssh stub.

- [x] 3.5 Extend the transcript read window to 2 MiB, filtering only the `"type":"assistant"` and `"type":"ai-title"` lines: remotely with one `grep` per type on the host (title: last line; usage: last 200), locally walking the window from the end (revised D5). Verified with tests that find the usage behind more than 64 KiB of attachments, locally and through the SSH stub, and that do not find it before the 2 MiB.

## 4. Panel columns

- [x] 4.1 Add the Herr., Sub, Ctx and Host columns (D9). The tool only appears in TRABAJANDO and NECESITA-PERMISO; Sub is empty with 0; Ctx shows `NN%` or `—`; Host shows `local`, the host or `?`. Verified with tests in `claude-manager-panel-test.el` and `claude-manager-remote-panel-test.el` that cover the spec scenarios.
- [x] 4.2 Document in `README.md` the new columns, the context window `defcustom`s and the limitation of sessions launched before upgrading. Verified by reviewing the README diff.

## 5. Integration

- [x] 5.1 Run `make test` and leave it green. Test by hand in Emacs with a real local session that uses a tool and launches a subagent, and observe Herr., Sub and Ctx. Record the result in the PR.
