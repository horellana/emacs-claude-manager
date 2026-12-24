# Design

## Context

See `proposal.md` (Why) and `specs/session-panel/spec.md` (requirements). The repository is empty; this change creates the package from scratch.

Verified facts that shape the design (`claude` CLI 2.1.346 and `claude-code.el` on its main branch, reviewed on 2026-12-14):

- `claude` accepts `--session-id <uuid>`, `--settings <file-or-json>`, `-n/--name <name>` and `-r/--resume <id-or-name>`.
- `claude-code.el` runs `claude` in eat, vterm or ghostel as an asynchronous process, and accepts extra arguments in `claude-code-program-switches`. It also exports `CLAUDE_BUFFER_NAME` to the process environment and exposes `claude-code-event-hook`, which is fed via `emacsclient --eval` from its `bin/claude-code-hook-wrapper` script.
- That wrapper calls `emacsclient` **synchronously**: Claude waits for the response. Also, if it were configured globally, it would also fire from sessions outside Emacs, with an empty `CLAUDE_BUFFER_NAME`.
- The transcripts `~/.claude/projects/<project>/<session-id>.jsonl` contain `{"type":"ai-title","aiTitle":"..."}` entries. It is an internal, undocumented format.
- Minor blocking in `claude-code.el`: `sleep-for 0.1` on launch and `sit-for 0.1` when sending commands.

## Goals / Non-Goals

**Goals:**
- That each session's state depends on explicit Claude Code events, not on interpreting the terminal text.
- That the session identity is known from launch, without having to reconcile it later.
- That the only coupling to internal Claude Code formats is optional and degrades without errors.

**Non-Goals:**
- Reimplementing the terminal or the sending of text to Claude (`claude-code.el` does it).
- Supporting several Emacs instances sharing the same registry.
- Measuring or showing token usage or cost.

## Decisions

### D1. Hosting behind an interface; own event channel
The panel code names no `claude-code.el` symbol. It talks to a **hosting interface** of five operations, defined with `cl-defgeneric` and dispatched on a backend object:

| Operation | Contract |
|---|---|
| `start (backend id dir args)` | Launches `claude` in a terminal in `dir`, with `args` (including `--session-id` or `--resume`, `--settings` and `--name`). Returns a handle. |
| `buffer (handle)` | The terminal buffer to show, or nil if it no longer exists. |
| `live-p (handle)` | Whether the `claude` process is still alive. |
| `kill (handle)` | Ends the process. It is idempotent. |
| `on-exit (handle fn)` | Registers `fn`, which is called once when the process ends for any reason. |

Planned implementations:
- `claude-code.el`: the production one, in a single adapter file.
- A **fake** backend, for tests: a process that replays events from fixtures.
- Later, optionally, an own one (`make-process` with eat or vterm).

The **event channel does not go through the backend**. The hooks we inject (D3) run an own script that forwards the payload to Emacs. The state depends only on that channel and on `on-exit`, so changing backend does not touch the state machine.
- *Alternative A*: using `claude-code-event-hook` and the `claude-code.el` wrapper. Rejected because it couples the state to the backend and because that wrapper waits for Emacs's response synchronously.
- *Alternative B*: own terminal from the start. Rejected for now because it duplicates solved work (scroll, bell, backends). The interface leaves that door open.
- *Why an interface with a single real backend*: the fake backend is an immediate second implementation, and allows integration tests without real `claude` or subscription usage.

### D2. Identity: Emacs's own id; Claude's `session_id` as data
Each session has an **Emacs id** (UUIDv4 generated when creating it), which is the key of the registry and the panel and never changes. On creation, the same value is passed as `--session-id`. In addition `:claude-session-id` is stored, the last `session_id` seen in the payloads, which is what `--resume` uses.

Each session's hook command carries the Emacs id as an argument (`claude-manager-hook <emacs-id>`). Events are associated by that id, not by the payload's `session_id`.

Reason: `/clear` sends `SessionEnd` with `reason: "clear"` and continues in the same process with another `session_id`. With `session_id` as the key, the row would look MUERTA with the process alive. That is why `SessionEnd` does not change the state (D4); `:claude-session-id` is updated with the next event.
- *Alternative*: using Claude's `session_id` as the key. Rejected because of `/clear`.
- *Unverified*: that `--resume <id>` keeps the same `session_id`. With this design it is not needed, because `:claude-session-id` is updated with whatever arrives. It is checked in manual test 8.1.

### D3. Hooks injected per session with `--settings`, sent by an own script
Each launch adds `--settings <json>` with hooks for the events D4 uses. Each hook runs `claude-manager-hook` (a script of the package), which reads the payload from stdin, trims it with `jq` to the fields D4 uses (`hook_event_name`, `session_id`, `notification_type`, `reason`, `transcript_path`) and forwards it, base64 encoded together with the Emacs id, with `emacsclient --no-wait --eval`. The trimming avoids Linux's limit of 128 KiB per argument (`PostToolUse` or `Write` payloads can exceed it). The base64 prevents the payload content from being evaluated as Lisp. Claude does not wait for Emacs. If the Emacs server does not respond, the script ends with code 0 and no output, so as not to alter Claude.
- **Dependencies checked before launching (revision 2026-12-14)**: when creating or resuming a session, Emacs resolves with `executable-find` the absolute paths of `claude`, `jq`, `emacsclient`, `base64` and `timeout`. If any is missing, it refuses with a `user-error` that lists the missing ones and launches nothing. The resolved paths of `jq`, `emacsclient`, `base64` and `timeout` are passed to the script in the hook command, so that it uses exactly those binaries even if Claude's `PATH` differs from Emacs's. Inside the hook the script still fails silently, so as not to break Claude's session. If a passed path ceases to exist (for example after `guix gc`), the script does not fall back to `PATH`: that session stops updating. Command format: `<script> <emacs-id> <socket> <jq> <emacsclient> <base64> <timeout>`, each argument with `shell-quote-argument`; with only 2 arguments the script keeps the `PATH` lookup (sessions launched before this version).
- *Alternative to jq*: parsing in Elisp (`json-parse-string`, already used on receipt). Rejected for the transport because the full payload does not fit in an `emacsclient` argument (128 KiB limit), and the alternatives (temporary file, own socket with `socat`, `emacs --batch` per event) add I/O, dependencies or latency.
- **Verified (S3)**: `emacsclient --no-wait` **does block** while the server Emacs is busy. Cutting it with a timeout loses the event. So the script launches `emacsclient` fully detached (`</dev/null >/dev/null 2>&1 &`) and ends instantly; the event arrives when Emacs is freed. `emacsclient` is wrapped in `timeout 60` so as not to leave processes hanging: an event that waits more than 60 s for a busy Emacs is lost.
- *Alternative*: hooks in `~/.claude/settings.json`. Rejected because it violates the requirement of not touching the global configuration and because it would make tmux sessions call Emacs.
- **Verified (S2, 2026-12-14, `claude` 2.1.346)**: the `--settings` hooks **add to** those of the other sources; they do not replace them. It was tested with a project `.claude/settings.json` as a substitute for the global one (same merge mechanism), without touching the global one. Both sets ran for `SessionStart`.
- **Verified (S2)**: the `session_id` of all payloads matches the `--session-id` passed at launch.

### D4. State machine

Events verified in spike S1 (2026-12-14, `claude` 2.1.346). The fixtures are in `test/fixtures/hooks/`.

| Event | Resulting state | Observed |
|---|---|---|
| `UserPromptSubmit` | TRABAJANDO | when sending a prompt |
| `PreToolUse`, `PostToolUse`, `PostToolUseFailure` | TRABAJANDO | `PreToolUse` arrives **before** the permission dialog; `PostToolUse` is the only signal after **approving** |
| `PermissionRequest` | NECESITA-PERMISO | immediate when the dialog is shown |
| `Notification` with `notification_type: "permission_prompt"` | NECESITA-PERMISO | backup: arrives about 6 s late, but covers requests that `PermissionRequest` does not emit (network in sandbox, according to the documentation) |
| `Notification` of another type (`idle_prompt`, etc.) | no change | — |
| `Stop`, `StopFailure` | TERMINÓ | end of the turn (`StopFailure` = API error) |
| `Interrupt` (`reason: "permission_denied"` or `"stop"`) | ESPERA | when **rejecting** a permission or pressing Esc no `Stop` arrives: without this event the session would stay TRABAJANDO forever |
| `SessionEnd` | no change | emitted with `/exit` (`prompt_input_exit`), with `/clear` (`clear`) and possibly with `/resume` inside the session, which leave the process alive. Revision 2026-12-14: treating it as MUERTA left dead rows with the process alive |
| visit to the buffer in TERMINÓ | ESPERA | detected with `window-buffer-change-functions` |
| the process ends (backend's `on-exit`) | MUERTA | **only** source of truth for MUERTA |

```
                 UserPromptSubmit / Pre|PostToolUse*
  ESPERA -------------------------------------------> TRABAJANDO
    ^  ^  ^                                             |   |   ^
    |  |  |          Interrupt (Esc)                    |   |   | PostToolUse
    |  |  +---------------------------------------------+   |   | (approved)
    |  |                                                    |   |
    |  |  visit to the buffer      Stop / StopFailure       |   |
    |  +------------------ TERMINO <------------------------+   |
    |                                                           |
    |       Interrupt (permission rejected)     PermissionRequest
    +------------------------------------- NECESITA-PERMISO <---+

  any live state --(on-exit)--> MUERTA --(resume)--> ESPERA
```

- **The resulting state depends only on the event, from any live state** (the table rules; the diagram arrows are the usual cases). This way, a lost event is corrected by the next one. Exceptions: the visit only acts in TERMINÓ, and `Notification`s that are not about permission change nothing.
- `Interrupt` with an unknown `reason` moves to ESPERA. `SessionEnd` does not change the state, whatever its `reason`.
- An unknown event does not change the state. An event of a MUERTA session is ignored.
- If `Stop` or `StopFailure` arrives while the session buffer is in the **selected window**, the state moves directly to ESPERA. Selecting a window that already shows the buffer counts as a visit (`window-selection-change-functions` in addition to `window-buffer-change-functions`).
- The inactivity `Notification` could not be captured in the spike (it did not arrive within 120 s after an interrupted turn). It does not affect the design because it does not change the state.

### D5. Hook handler: O(1) and deferred
The handler validates the payload, updates the in-memory state and schedules **one** redraw with `run-with-timer 0`, which is rescheduled if one is already pending. It does no I/O, reads no transcripts, does not save the registry and does not redraw inside the hook: any save triggered by an event (for example, a new Claude `session_id`) is scheduled with a timer. It returns `nil` immediately. This meets the 50 ms limit of the spec, because the heavy work stays outside the hook.

This is the external input boundary: the base64 is decoded, the JSON is validated against the expected fields (`hook_event_name` and `session_id` as strings) and the Emacs id must match a registered session. Events that do not comply are discarded without errors.

### D6. Automatic name: lazy read of the transcript
After a `Stop` event of a session without a manual name, an idle timer reads the end of the transcript backwards (at most 64 KiB) looking for the last `ai-title` entry. If it fails because of a missing file, invalid JSON or a nonexistent field, the current name is kept without visible errors. If there is a manual name, it is passed with `--name` on resume. The last title read is saved in the registry (`:title`), so after restarting Emacs the row keeps the automatic name. Renaming with empty text removes the manual name and goes back to the automatic one.

**Verified (S3, 2026-12-14, `claude` 2.1.346)**: the `ai-title` entry is already in the transcript when the `Stop` of the **first** turn arrives, and in the two sessions observed it was repeated with the same value in the second turn. It was not observed to change.

### D7. Tags with `project.el`
`project-current` is used on the launch directory. The project tag is the name of the root directory; if the launch directory is different, its name is added. Without a project, the tag is just the name of the directory. Tags are computed only once, when creating the session, and afterwards only change through user editing.

### D8. Persistent registry
It is saved in an `.eld` file (`prin1` of a list of plists) in `(locate-user-emacs-file "claude-manager/sessions.eld")`.
- Format: `(:version 1 :sessions (( :id "uuid" :claude-session-id "uuid" :dir "..." :name "..."|nil :title "..."|nil :tags (...) :created <time>) ...))`. `:id` is the Emacs id (D2).
- **Compatibility**: it reads only `:version 1`. The file is read with `read`, never evaluated. An unknown version, an unreadable file or one with an unexpected shape leaves the panel empty, warns and **moves the file** to `sessions.eld.bad-<date>` without modifying it; subsequent writes create a new file. A 0-byte file counts as empty. Each entry is validated by type (`:id`, `:dir` and `:claude-session-id` strings; `:name` and `:title` string or nil; `:tags` list of strings; `:created` number); an invalid entry sends the file to quarantine. A system read error (for example, no permissions) is not corruption: it warns with the cause and the file is not moved. While the file could not be read, saves are skipped with a warning and the sessions live only in memory, so as not to overwrite the user's registry with an empty one. Unknown keys are ignored on read and preserved on write.
- **Durability**: atomic write (temporary file in the same directory and `rename-file`). It is written only when something persistent changes (create, rename, edit tags, forget, new title or new Claude `session_id`), not on every state event. The state is not persisted: when Emacs starts, every registered session without a live process is MUERTA.
- *Alternative*: SQLite (included since Emacs 29). Rejected as excessive for tens of rows with a single writer.

### D9. Panel: `tabulated-list-mode` + `transient`
`tabulated-list-mode` (included in Emacs) is used plus `transient` for the `?` menu. Since the list is flat, `magit-section` adds nothing.

Texts: states in Spanish as in the spec (`PERMISO`, `TERMINÓ`, `TRABAJANDO`, `ESPERA`, `MUERTA`; needs permission, finished, working, waiting, dead); time as `10s`, `5m`, `2h`, `3d`; tags separated by a space.

Default keys: `RET` open, `c` create, `r` rename, `t` tags, `k` kill, `x` forget, `R` resume, `g` refresh, `n`/`p` move, `?` menu.

The redraw keeps the cursor row by session id, not by position, because the order changes with the states. A 1 s timer updates the time column only while the panel is visible; it is also started when the panel becomes visible through a window change (for example `C-x b`), not only on redraw.

## Risks / Trade-offs

- [Two events very close together arrive out of order, because each one travels in a detached `emacsclient`] → Low probability; a late `PostToolUse` after `Stop` would leave the row in TRABAJANDO until the next event. Documented as a limitation.
- [`/clear` and Emacs dies before the next prompt] → The new id is not saved yet and `R` resumes the previous conversation. Documented as a limitation.
- [Claude Code adds or changes hook events] → The D4 table is total and unknown events do not change the state; the fixtures pin the verified payloads.
- [`--settings` replaces the user's hooks instead of adding to them] → Spike S2 before implementing D3.
- [The `ai-title` format changes or disappears] → D6 degrades to the directory name. The panel does not depend on it to work.
- [Busy Emacs (GC, synchronous command) delays the hooks] → The real limit is that of Emacs's main thread. D5 minimizes our share, but we cannot guarantee the `emacsclient` time if Emacs is busy for another reason.
- [The Emacs server is not active] → When creating the first session, if this Emacs has no server, it is started with `server-start` and a message warns. The hook command points to the socket of **this** Emacs, not to the default socket.
- [API changes in `claude-code.el`] → Only the adapter backend names its symbols (D1). The adapter uses claude-code.el **internal** functions (`claude-code--start`, `claude-code--directory`, `claude-code--prompt-for-instance-name`, `claude-code--kill-buffer`, `claude-code--auto-mode-enabled`, `claude-code--finish`), because the public API always asks for the instance name and uses the project root as the directory. This makes the coupling fragile to any update. We pin a tested minimum version; if it breaks, the backend is replaced without touching the rest.
- [`emacsclient --no-wait --eval` does not behave as expected] → Verified in 2.2. Plan B: `emacsclient --eval` with a short timeout in the script.
- [Two Emacs instances at once write the same registry] → Out of scope (Non-Goals). The last one to write wins.

## Migration Plan

Not applicable: it is a new package and migrates no data. Rollback consists of uninstalling the package and deleting `claude-manager/sessions.eld`. Since the global Claude Code configuration is not touched, there is nothing else to revert.

## Open Questions

- Minimum Emacs version (29 or 30). It does not change the design; it is fixed when packaging.
- Whether `k` should also offer to forget the session in a single step. It can be adjusted without changing the spec.
