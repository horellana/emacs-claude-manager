# Tasks

## 1. Spikes (resolve risks before building)

- [x] 1.1 S1: capture the real JSON payloads of the hook events with `claude` 2.1.346 and save them anonymized in `test/fixtures/hooks/`. Result: 10 fixtures; `PermissionRequest` (immediate) and `Interrupt` (rejection and Esc) added to D4; `notification_type: "permission_prompt"` distinguishes the permission. `idle_prompt` was not captured (it does not change the state). Verification: fixtures in the repo and D4 rewritten with the verified table.
- [x] 1.2 S2: confirm whether `--settings <json>` with hooks adds to the other sources or replaces them. Result: **it adds** (tested with a project settings file as a substitute, without touching the global one; matches the documentation). Verification: result recorded in D3.
- [x] 1.3 S3: measure when `ai-title` appears in the transcript. Result: present at the `Stop` of the first turn; did not change in the second (2 sessions). Verification: observation recorded in D6 with version and date.

## 2. Skeleton and environment

- [x] 2.1 Create the package structure (`claude-manager.el` with package header, `test/`, `Makefile` or `Eldev` with `test`, `lint` and `compile` targets) and a Guix `manifest.scm` with Emacs, `claude-code.el`, `eat` and `transient`. Verification: `make test` runs (0 tests) and `make compile` gives no warnings.
- [x] 2.2 Walking skeleton: command that launches a session via `claude-code.el` with `--session-id` and `--settings` (`Stop` hook → `claude-manager-hook` script → `emacsclient --no-wait --eval`) and shows the event with `message`. Verification: manual test documented in `README.md` (launch, send "hola", see the message); `~/.claude/settings.json` unchanged, checked with `sha256sum` before and after; confirm that `--no-wait` does not make Claude wait.

## 3. Session model and state machine

- [x] 3.1 In-memory session model (id, dir, manual name, tags, state, timestamp of the state change) and pure transition function `(state, event) -> state` according to D4. Verification: ERT tests with a table that covers every scenario of "Observable state of each session", including unexpected events in each state.
- [x] 3.2 Validation of the hook payload at the boundary (D5): required fields, registered `session_id`; the rest are discarded. Verification: ERT tests with the fixtures of 1.1 and with malformed payloads (invalid JSON, missing fields, unknown id) that are discarded without errors.
- [x] 3.3 Order by attention and tie-break by age. Verification: ERT tests of the scenarios of "Order by attention".

## 4. Hosting and event channel

- [x] 4.1 Hosting interface (D1: `start`, `buffer`, `live-p`, `kill`, `on-exit`) and fake backend that replays events from fixtures. Verification: ERT contract suite that passes against the fake backend (`kill` idempotent, `on-exit` called exactly once, `buffer` nil after dying).
- [x] 4.2 `claude-manager-hook` script and generation of the `--settings` JSON with the D4 events. Verification: test that passes each fixture through the script to a test Emacs server and checks that it arrives; with the server off the script exits with code 0, no output, in less than 1 s.
- [x] 4.3 `claude-code.el` backend (the only file that names its symbols): `start` with `--session-id`/`--resume`, `--settings` and `--name`. Verification: the contract suite of 4.1 passes against this backend with `claude-code-program` pointing to a fake `claude`; a test checks that no other file of the package mentions `claude-code-`.
- [x] 4.4 Deferred handler (D5): update state and coalesce the redraw in a timer. Verification: test that sends 100 consecutive events and checks a single scheduled redraw; measure the handler time and record the p99 (target < 50 ms) with machine and Emacs version.
- [x] 4.5 Transition from TERMINÓ to ESPERA when the buffer becomes visible (D4). Verification: ERT test that shows the buffer in a window and checks the state change.
- [x] 4.6 Warning if the Emacs server is not active when creating the first session. Verification: test with the server off that checks the warning.

## 5. Name and tags

- [x] 5.1 Automatic tags with `project.el` (D7). Verification: ERT tests of root, subfolder and no project, using temporary directories with `.git`.
- [x] 5.2 Effective name with priority manual > `ai-title` > directory, and lazy read of the end of the transcript (D6). Verification: ERT tests with fixture transcripts (with title, without title, broken JSON, missing file, changed title) and a test that the manual name is never overwritten.

## 6. Persistence

- [x] 6.1 Versioned `.eld` registry with atomic write and compatibility policy (D8). Verification: ERT tests of round trip, that unknown keys are preserved, that an unknown version or a corrupt file is not overwritten, and that a process interrupted between the write and the `rename` leaves the previous file intact.
- [x] 6.2 On startup, load the registry and mark as MUERTA every session without a live process. Verification: ERT test of the "Restart Emacs" scenario.

## 7. Panel

- [x] 7.1 Panel mode with `tabulated-list-mode`: state, name, tags and time columns; order by attention; cursor kept by id on redraw. Verification: ERT tests that render a set of sessions and check the row order and that the cursor follows the session when it changes position.
- [x] 7.2 Commands and keys (`RET`, `c`, `r`, `t`, `k`, `x`, `R`, `g`, `n`/`p`) with confirmation on `k` and `x`. Verification: ERT tests per command, including cancelling the confirmation.
- [x] 7.3 `transient` menu on `?` with all the commands. Verification: test that checks that every command of 7.2 appears in the menu.
- [x] 7.4 1 s timer for the time column, active only with the panel visible. Verification: ERT test that checks that the timer is cancelled when the panel is hidden.
- [x] 7.5 Document installation (Guix and `package-vc`), Emacs server requirement, keys and limitations (only sessions launched from Emacs, `ai-title` as best effort) in `README.md`. Verification: follow the README in a clean Emacs (`emacs -Q` plus the manifest) and reach the panel with a live session.

## 8. Full verification

- [x] 8.1 Manual test with real `claude` and the subscription: three sessions in two projects; force a permission request, finish a turn, kill a process, restart Emacs and resume. Check every scenario of the spec and record the result (pass/fail per scenario) in the PR. Verification: complete checklist in the PR description and `~/.claude/settings.json` unchanged (`sha256sum`).
- [x] 8.2 Non-blocking test with four sessions working at once while another buffer is edited; record the p99 of the handler measured in 4.2 under that load. Verification: numbers recorded with machine, Emacs version and method.
  - Result (2026-12-14, AMD Ryzen 7 PRO 4750U, 16 threads, Linux 7.3.6, GNU Emacs 31.1 from the manifest, commit c349bf2): two 30 s runs; ~3500 events each. `claude-manager-hook-receive` handler: p50 0.030/0.031 ms, p99 0.217/0.219 ms, max 0.603/0.501 ms. 10 ms "typing" timer in another buffer: p50 10.0 ms, p99 10.8/10.6 ms, max 34.6/29.4 ms.
  - Method: variant of T115 in `emacs --batch` (without redisplay). Four sessions with the test backend; an `sh` fires in parallel, every ~20 ms, the real `bin/claude-manager-hook` (via `emacsclient`) per session with the UserPromptSubmit, PreToolUse, PostToolUse and Stop fixtures. Duration of each call measured with an `:around` advice. Editing is simulated with a 10 ms timer that inserts into another buffer; the real interval between firings is measured. Real `claude` was not used.

## Workflow follow-up

- Archive the change (`openspec archive add-session-panel`) when the reviewer approves and the project's review requirements are met.
