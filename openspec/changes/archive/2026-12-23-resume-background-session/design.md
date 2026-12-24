# Design

## Context

Today, on resume, the only check is whether a live process of the conversation remains, and only remotely: the preflight searches with `pgrep -f "--(resume|session-id) ID"` and returns `:orphan` with its process group. Then `claude-manager-core--resume-remote` asks and kills that group with a second `ssh` limited to 15 s. Locally, `claude-manager-resume` launches `--resume` without checking anything.

A Claude Code background session does not show up in that search, because its process is `claude bg-spare --bg-spare <socket>`, a child of `claude bg-pty-host` and of `claude daemon run`. What the host does offer, as observed on `mac` with Claude Code 2.1.346:

- `claude agents --json` (without `--all`) prints a JSON array with the active sessions. Each background entry has `kind: "background"`, `id` (the short id, 8 hex), `sessionId` (the full UUID), `state` and `pid`, which may be `null`. Stopped sessions (`state: "stopped"`) only appear with `--all`. It takes between 0.11 and 0.14 s.
- `claude stop <id>` stops the session and keeps the conversation. Afterwards, `claude --resume` works.
- If `claude --resume <uuid>` is launched while the session is still in the background, it exits with code 1 and the message "That session is running in the background (<id>)…".

Observed on `mac` with Claude Code 2.1.357 (manual test of 2026-12-23):

- `/background` creates a new conversation with another `sessionId` and ends the terminal's process. The old transcript receives the entry `{"type":"continued-in","sessionId":VIEJO,"continuedInSessionId":NUEVO}`.
- The copy's transcript has no turns (`user` or `assistant`) until one works in it. While it has none, `claude --resume NUEVO` exits with code 1 and "No conversation found with session ID". With a turn of its own, `--resume NUEVO` opens the whole conversation, with what came before and what was done in the background.
- The old one can be resumed even if the copy is still alive. If it is later moved to the background again, the old transcript receives another `continued-in` entry.
- Some background sessions run as `claude --session-id ID --fork-session --resume …`, not as `bg-spare`. That command line does match the orphan `pgrep`.

## Goals / Non-Goals

**Goals:**
- Not launching `--resume` on a conversation that is still in the background, neither locally nor remotely.
- Offering to stop it, with the same pattern of question and bounded wait already used with the remote orphan.
- Resuming the conversation with the latest thing done in it, also if `/background` moved it to another `sessionId`.
- No extra ssh connection when the conversation is not in the background.

**Non-Goals:**
- Opening the background session with `claude attach` from Emacs. That session does not carry the `--settings` hooks, so the panel would not receive its events. The refusal message only says how to open it by hand.
- Detecting live local interactive processes of the conversation (the local orphan case). It is a separate gap.
- Showing in the panel the background sessions that were not launched from Emacs (out of scope according to `CLAUDE.md`).

## Decisions

1. **Source: `claude agents --json`.** It is the only interface that relates the `sessionId` to the short id that `claude stop` needs. Rejected alternatives: `pgrep` of the `bg-spare`, because its command line does not carry the conversation id, and reading the sockets or files of `/tmp/cc-daemon-*`, which are an internal format with no contract and depend on the operating system.

2. **What counts as "still in the background":** any entry of the list without `--all` with `kind == "background"` and `sessionId` equal to any of the ids of the conversation's chain (decision 9), whatever its `state` or even if `pid` is `null`. `blocked` entries without `pid` were observed in the list. The manual test showed that `claude -p --resume` does not reject them, but the interactive `--resume` was not tested without stopping them. Stopping them keeps the conversation, so they are still treated as active. `interactive` entries do not count: remotely the orphan already covers them.

3. **A single interpreter of the JSON, in Elisp.** A pure function receives the text of `claude agents --json` and the UUID, and returns the short id or nil. It returns nil if the JSON is invalid, is not an array or there is no match. The returned id must satisfy `\`[A-Za-z0-9][A-Za-z0-9_-]\{0,63\}\'`: the first character is alphanumeric so that an id like `--all` does not reach `claude stop` as an option. If it does not satisfy it, it is discarded as no match and logged with `message`. If several background entries have the same `sessionId`, the first one in the array is returned; the others are still listed, so the stop wait fails and nothing is launched. This validates at the edge, in a single place, and is tested without processes.
   - Remotely, the preflight script adds a line `agents=<JSON>` with the output of `timeout 5 claude agents --json </dev/null 2>/dev/null | jq -c .`, and only when `resume=1`. `jq -c` ensures that the JSON stays on a single line; `jq` and `timeout` are already mandatory remote programs; with `timeout 5`, a hung `claude agents` leaves `:background` as nil instead of exhausting the preflight's 10 s limit. The preflight plist gains `:background` (short id or nil). Rejected alternative: filtering with `jq` inside the script, because it would give two implementations of the filter, one locally and another remotely.
   - Locally, `claude agents --json` is run with `make-process` and a 5 s limit. If it exceeds the limit, exits with a code other than 0 or there is no `claude`, it is taken as "no background".

4. **Fail open on detection, closed on the stop.** If the query is not available (an old `claude` without `agents`, a failure or unreadable JSON), it resumes as today. In that case Claude Code still rejects the `--resume` with its own message, which is the current behavior, so nothing gets worse. If the user agrees to stop the session and the stop is not confirmed, a `user-error` is raised and nothing is launched, so as not to open a terminal that will die at once.

5. **Stop and confirmation.**
   - Remotely, a second synchronous `ssh` with a 15 s limit, like `claude-manager-core--end-orphan`, runs a script that does `claude stop <id>` and checks every 0.2 s, up to 10 s, whether the `sessionId` is still in `claude agents --json` (with `jq -e`). It exits with 0 if it disappeared and with 1 if not. If `claude agents` fails or its output is not JSON during the wait, that check counts as "still there": the stop is confirmed only with a list that was read and no longer contains it. The id goes in POSIX quotes and already arrives validated by decision 3. The script also receives the preflight's `timeout` path: `claude stop` goes with `timeout 5`, each `claude agents` of the wait with `timeout 3`, and the whole script runs under `timeout 14` (`exec timeout 14 sh -c …`), which kills its whole process group; the inner `timeout`s carry `--foreground` to stay in that group (without the option, GNU `timeout` creates its own group and its child survives the outer one). `--foreground` exists in GNU coreutils and in the macOS BSD `timeout` (`/usr/bin/timeout`, checked on `mac` on 2026-12-15); a `timeout` without that option makes the stop fail, with the "could not stop" error. That way it ends by itself before the 15 s limit of the `ssh` and leaves no processes alive on the host even if `claude` hangs; an end by `timeout` (124) counts as failure.
   - Locally the same is done from Elisp: `claude stop` with a 5 s limit, and then the query every 0.5 s up to 10 s, with the same rule: a failed query counts as "still there".
   - Both waits block Emacs for about 15 s at most. It is acceptable because it is an interactive command of the user, the same as today's remote orphan, and not a hook handler.

6. **Order with the remote orphan.** The background session is handled first and the orphan afterwards. If both existed, each has its own question. The preflight is not run again after the stop. The orphan is searched with all the ids of the chain, and a process that already represents the background session does not count as an orphan: the `pid` of a `background` entry of `claude agents` or one whose command line carries `--bg-pty-host`. Without that rule, the same session would give two questions.

7. **Texts.**
   - Question: `La conversación sigue en segundo plano (ID)[ en HOST]. ¿Detenerla y retomarla aquí? ` (the conversation is still in the background; stop it and resume it here?)
   - Refusal: `La conversación sigue en segundo plano[ en HOST]: ábrela con «claude attach ID»` (the conversation is still in the background: open it with that command)
   - Failure: `No se pudo detener la sesión en segundo plano ID[ en HOST]` (the background session could not be stopped)

8. **Option `claude-manager-resume-stop-running`.** It is a `defcustom` in `claude-manager-core.el`, in the group `claude-manager`, of type `(choice (const :tag "Preguntar" ask) (const :tag "Detener sin preguntar" t) (const :tag "No detener nunca" nil))` (the tags mean ask, stop without asking and never stop), with default value `ask`. It is consulted in a single point, which replaces each `y-or-n-p` (local and remote background, and remote orphan): `ask` asks as until now; `t` proceeds as if the answer were yes; `nil` gives the same `user-error` as answering no, without asking. The stop and its failure do not change: with `t`, a stop that is not confirmed still ends in the failure `user-error` and launches nothing. An unknown value is treated as `ask`, because it is the only one that does not act without the user. Rejected alternative: two options, one for background and another for the orphan; the user preferred a single one because in both cases the question is the same: stop what is still running in order to resume here.

9. **Follow the continuation of the conversation.** On resume, the *chain* of ids is computed: it starts at the session's `claude-session-id` and follows the `continued-in` entries of each transcript.
   - The transcript of an id is searched as `*/ID.jsonl` in `${CLAUDE_CONFIG_DIR:-$HOME/.claude}/projects`. Only its end is read, with the same window as `ai-title`.
   - A `continued-in` entry counts only if it is the last among those of type `user`, `assistant` and `continued-in`. If there are later turns, the user resumed the old conversation and continued in it, so the continuation is no longer the latest thing. The type is looked up in the JSON object of the line, not with a text search, because a turn can quote that very string.
   - `continuedInSessionId` must be a UUID; if not, it is ignored. The chain is cut at a repeated id and after 10 hops.
   - To detect the background, each id of the chain is tried, from last to first. The question, the stop and the wait use the id that matched.
   - The last id of the chain whose transcript has some turn is resumed. If none has one or nothing can be read, the saved id is resumed, as until now.
   - That id is computed again after stopping the background session, because the copy could have had its first turn while the question was open. Remotely it is returned by the stop script itself, without another `ssh`.
   - On launch, the resumed id becomes the session's `claude-session-id` and is saved in the registry. If the user answers no, or the stop fails, the saved id does not change.
   - Remotely the chain is computed in the preflight script with `jq`, which is already mandatory, and arrives as `chain=ID` lines in order and a `target=ID` line. Locally it is computed in Elisp. There are two implementations because bringing the transcripts to Emacs would cost another `ssh`; the same test cases are applied to both.

   Rejected alternatives:
   - Relating the copy by `cwd` and `name` in `claude agents`: two conversations can share both.
   - Reading the id from the terminal's `backgrounded · e39f6161` output: it is interface text, only gives the short id and is lost if Emacs is closed.
   - Updating the `claude-session-id` when the terminal dies: remotely it would require one `ssh` for each session that dies, and would not fix those already in the registry.

## Risks / Trade-offs

- [`continued-in` is an internal Claude Code format and may change] → Best effort: if it does not appear, the saved id is resumed, which is the previous behavior. The fields used are pinned in the tests.
- [`/fork` also creates a background copy, but the user stays in the original; it is not known whether it writes `continued-in`] → If it writes it and there are later turns, the last-one rule discards it. The case without later turns is checked in the manual test.

- [`claude agents --json` and `claude stop` are a Claude Code interface with no guaranteed compatibility] → They are read as best effort (decision 4). The fields used (`kind`, `sessionId`, `id`) are pinned in the interpreter's tests, so that a format change shows as "no detection" and not as a failure.
- [`claude agents` could start the daemon if it is not running] → It was not observed, not even in the manual test of 2026-12-23 with an empty `CLAUDE_CONFIG_DIR`.
- [`blocked` entries without `pid` might not prevent `--resume`, and then it asks needlessly] → The cost is one extra question and a stop that keeps the conversation. `claude -p --resume` worked on one of them, so the question is probably superfluous. Restricting it is left for a later change.
- [The remote preflight is a bit slower and its output larger] → The query is only made with `resume=1` and adds about 0.1 s. With `--all` off, the list stays small.
