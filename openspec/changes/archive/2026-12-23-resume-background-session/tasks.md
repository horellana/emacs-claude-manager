# Tasks

## 1. Interpreter of `claude agents --json`

- [x] 1.1 Add the pure function that receives the text of `claude agents --json` and a UUID and returns the short id of the first `kind: "background"` entry with that `sessionId`, or nil (design, decisions 2 and 3). Verify with unit tests covering: a match; only other conversations; an `interactive` entry with the same `sessionId`, which does not count; `state: "blocked"` with `pid: null`, which counts; JSON that is invalid, not an array or empty; an id that does not satisfy `[A-Za-z0-9][A-Za-z0-9_-]{0,63}` (including `--all`), which is discarded; and two entries with the same `sessionId`, which returns the first.

## 2. Resume locally

- [x] 2.1 Add the local query `claude agents --json`, with `make-process` and a 5 s limit, which returns nil if it exceeds the limit, exits with a code other than 0 or fails to start. Verify with tests that use a `claude` stub in `test/bin`: a normal response, an exit with code 1 and a stub that hangs and is cut off at 5 s.
- [x] 2.2 Add the local stop: `claude stop <id>` with a 5 s limit and a check every 0.5 s, up to 10 s, that the entry disappeared; if not, `user-error` "No se pudo detener…" (could not stop). Verify with stub tests: a case where it disappears after the stop and another where it never disappears, where nothing is launched.
- [x] 2.3 Integrate into `claude-manager-resume` the question and the stop before `--resume` (texts in decision 7). Verify with core tests on the fake host the scenarios of `specs/session-panel/spec.md`: yes, no (`user-error` with `claude attach ID`, without launching and the session is still MUERTA), failure of the stop and no background (it does not ask).

## 3. Resume remotely

- [x] 3.1 In the preflight script, with `resume=1`, emit `agents=<jq -c>` and add `:background` to the plist through the interpreter of 1.1. Verify in `claude-manager-remote-preflight-test.el` with a remote stub of `claude agents`: match, no match, `agents` not supported (`:background` nil, without error) and that with `resume=0` it is not consulted.
- [x] 3.2 Add the remote stop script (`claude stop` and a wait of up to 10 s with `jq -e`; exits with 0 or 1) and its execution with an `ssh` limited to 15 s. Verify with tests of the script under `sh` and `dash` with a `claude` stub (stops / does not stop), as in `claude-manager-end-orphan-script-test.el`.
- [x] 3.3 Integrate into `claude-manager-core--resume-remote` the question and the stop of the background session before handling the orphan (decision 6). Verify with tests in `claude-manager-remote-core-test.el` the scenarios of `specs/remote-sessions/spec.md`, checking that without background no extra `ssh` is opened.
- [x] 3.4 Document in `README.md`, in the section on resuming sessions, the case of the background session and the question to stop it. Verify that the text matches the messages of decision 7.

- [x] 3.5 Bound the remote stop script with the preflight's `:timeout` path (decision 5): `timeout 5` on `claude stop`, `timeout 3` on each `claude agents` and `timeout 14` for the whole script. Verify with tests of the script under `dash` and `bash`: with `stop-hang` and with `agents-hang` it exits with a code other than 0 in less than 15 s and no stub process remains alive; tests T21–T26 stay green.

## 4. Overall verification

- [x] 4.1 Run `make compile`, `make lint` and `make test` inside `guix shell --pure -m manifest.scm` and verify that they pass without warnings.
- [x] 4.2 Manual test on `mac` with a remote session moved to the background: resume and answer no (it keeps running and the message names `claude attach`), then resume and answer yes (it stops, the terminal opens, events reach the panel), and repeat with `claude-manager-resume-stop-running` set to `t` (it stops without asking). Note whether `claude agents` started any daemon and whether a `blocked` entry without `pid` prevented `--resume` (risks of the design), and that a hung stop leaves no `claude` processes on the host (`timeout --foreground`, decision 5).
  - Result (2026-12-23, `mac`, Claude Code 2.1.357, isolated Emacs): **does not pass** (fixed in group 6 and repeated in 6.8). `/background` creates a conversation with a new `sessionId`, different from the panel's `claude-session-id`, so detection does not match: on resume nothing is asked and the old conversation is reopened, without what was done in the background, while the copy is still alive. The old transcript does link it: `{"type":"continued-in","sessionId":VIEJO,"continuedInSessionId":NUEVO}`.
  - With the `claude-session-id` changed by hand to the new id, the rest works: with "no" it keeps running and the message names `claude attach ID`; with "yes" and with the option set to `t` (without asking) it stops, the terminal opens with the turns made in the background and `UserPromptSubmit` and `Stop` reach the panel. The "yes" with events was tested on an entry without `pid`; on one with `pid` the stop was confirmed, but it had no turns of its own.
  - A session moved to the background without any turn of its own cannot be resumed after stopping it: `--resume` says "No conversation found with session ID" and the terminal dies.
  - A `blocked` entry without `pid` does not prevent `--resume` (tested with `claude -p --resume`): there the question is superfluous.
  - `claude agents --json` did not start any daemon, not even with an empty `CLAUDE_CONFIG_DIR`. There was already one running with the normal configuration.
  - Hung stops (stub on `mac`, with `stop` and with `agents` hung): exit 124 at 14 s and no remaining process.

## 5. Option to stop without asking

- [x] 5.1 Add the `defcustom` `claude-manager-resume-stop-running` (decision 8) and use it in the confirmation of the background (local and remote) and of the remote orphan. Verify with core tests on the fake host and the fake remote, for each case (local background, remote background, remote orphan): with `t` there is no question, it stops and launches; with `nil` there is no question, the refusal `user-error` comes up, nothing is stopped or launched; with `ask` the current behavior is kept; with `t` and a stop that fails, failure `user-error` without launching; an unknown value asks; and that the default value is `ask` and the option is in the group `claude-manager`.
- [x] 5.2 Document the option in `README.md`, in the section on resuming sessions, with its three values. Verify that the names and values match decision 8.

## 6. Follow the continuation of the conversation

- [x] 6.1 Add the local function that, given a `claude-session-id`, returns the chain of ids and the id to resume (decision 9). Verify with unit tests on test transcripts: without `continued-in`; a copy with turns; a copy without turns or without transcript, which resumes the previous one; two hops; turns later than `continued-in`, which void it; two `continued-in` entries, where the last one counts; a turn that quotes the text `"type":"continued-in"`; a `continuedInSessionId` that is not a UUID; a cycle; more than 10 hops; broken JSON lines; missing transcript; and `CLAUDE_CONFIG_DIR` defined.
- [x] 6.2 Use it on local resume: detect the background with any id of the chain, compute the id again after the stop, launch with it and save it in the registry. Verify with core tests on the fake host the scenarios of "Resume the continuation of a local conversation", and that after a "no" or a failed stop the saved id does not change.
- [x] 6.3 In the preflight script, with `resume=1`, emit `chain=` and `target=`, and validate them as UUIDs when building the plist. Verify under `dash` and `bash` with the same cases as 6.1, that an invalid response leaves the saved id and that with `resume=0` nothing is emitted.
- [x] 6.4 Search for the orphan with all the ids of the chain and exclude the processes of the background session (decision 6). Verify with preflight tests: an orphan of the copy is detected; the `pid` of a `background` entry and a process with `--bg-pty-host` do not count; a real orphan next to a background session still counts.
- [x] 6.5 Use the chain on remote resume: the stop script returns the id to resume, and that id is launched and saved. Verify with tests of the script and of `claude-manager-remote-core-test.el` the scenarios of "Resume the continuation of a remote conversation", and that no more `ssh` is opened than before.
- [x] 6.6 Document in `README.md`, in the section on resuming sessions, that after `/background` the continuation is resumed, and the case without turns. Verify that it matches the specs.
- [x] 6.7 Run `nice -n 20 make compile`, `lint` and `test` inside `guix shell --pure -m manifest.scm` and verify that they pass without warnings.
- [x] 6.8 Repeat on `mac` test 4.2 with `/background` and without touching the registry by hand: "no", "yes" and `t`, with a turn in the copy and with none, checking that events reach the panel. Also check whether `/fork` writes `continued-in`. Note the result and mark 4.2 if everything passes.
  - Result (2026-12-23, `mac`, Claude Code 2.1.357, isolated Emacs, without touching the registry by hand): **passes**.
  - Copy without turns: it asks about it; with "no" it keeps running and the message names `claude attach ID`; with "yes" it stops and the previous conversation opens.
  - Copy with turns made with `claude attach` (the saved id was still the old one): with "yes" it stops and opens with those turns, the new id is saved and `UserPromptSubmit` and `Stop` arrive.
  - With `/background MENSAJE`, the copy's hook gets to notify the panel and the saved id is already the new one before resuming. "Yes" and the option set to `t` (without asking) work and events arrive.
  - `/fork` does not write `continued-in`. A separate problem, predating this change: the fork inherits the session's hooks, so its events change the row's `claude-session-id` and title even though the user is still in the original.

## Workflow follow-up

- Open a new PR to `dev` with group 6 when `reviewer` approves. Groups 1 to 5 are already merged.
- Archive the change when it is merged.
- Separate change: the hooks inherited by the `/fork` and `/background` copies change the row's `claude-session-id`. After `/fork` the fork would be resumed (seen in 6.8); if a copy without turns emitted an event, an id that cannot be resumed would be saved (deduced in the review, not observed).
- Minor differences between the local and remote chain, accepted: a turn later than `continued-in` with text that Emacs cannot decode, and a transcript without a final newline.
