# Tasks

## 1. Title and buffer name (pure functions)

- [x] 1.1 Add `claude-manager-naming-clean-title`: removes the leading status mark (a non-alphanumeric character followed by a space), collapses spaces and newlines, removes control and bidi characters, and returns nil if it ends up empty (D2, D2b). Verified with unit tests for `"✳ Fix parser"`, `"◑ Fix parser"`, `"✳ "`, `""`, a title without a mark and a title with newlines.
- [x] 1.2 Add `claude-manager-naming-buffer-name` and the defcustom `claude-manager-buffer-name-max-length` (60): `*claude-manager:<place>*` without a name, `*claude-manager:<place>* <name>` with a name, truncated with `…` and on one line (D4). Verified with unit tests of the scenarios "Local session", "Remote session" and "Long name or with newlines", and that the result is not a name that claude-code.el recognizes as its own.

## 2. Title notice from the backend

- [x] 2.1 Add the generic `claude-manager-host-on-title (handle fn)` in `claude-manager-host.el` and its implementation in the fake backend, with a way to emit a title from the tests (D1). Verified with the contract in `test/claude-manager-host-contract.el`: the registered fns receive each emitted title, in order, and a handle without titles does not call them.
- [x] 2.2 Implement `on-title` in eat with `set-title-function`, installed in `eat-exec-hook` (D1). Verified with a test of `claude-manager-host-eat-test.el` whose program emits `ESC ] 0 ; ✳ Fix parser BEL` and checks that the fn receives `"✳ Fix parser"`, and with the common contract passing for eat.

## 3. Session and buffer name in core

- [x] 3.1 Connect `on-title` when creating and resuming a session: clean, ignore nil or equal to the current title, and if it changes store `session-title`, schedule the registry save and the redraw (D2, D3). The title is stored even if there is a manual name, also from the transcript. Verified with tests on the fake backend of the session-panel scenarios "The title arrives through the terminal before the end of the turn", "Only the status mark changes" (the registry is written only once), "Empty terminal title", "The user renames the session" and "Title generated while there was a manual name", and of the remote case with the session in `/ssh:mac:…`.
- [x] 3.2 Add `claude-manager-core--sync-buffer-name` and call it when applying a new title, in `claude-manager-rename` and when starting or resuming a session (D4). Verified with tests on the fake backend of the session-terminal scenarios "The buffer follows the generated title" (the process is still alive), "The buffer follows the manual name", "Two sessions with the same name" and "The user renamed the buffer by hand", and that a resume starts with the stored title in the buffer name.
- [x] 3.3 Check that nothing reads `claude-manager-host-eat--buffer-name` outside startup and that the existing buffer name tests are still green. Verified with `nice -n 20 make test` green and with `nice -n 20 make compile lint`.
- [x] 3.4 Document in the README the name of the buffers, that they follow the Claude Code title and the manual name, that the title is set at the start of the conversation, the defcustom of the maximum length and that a regexp on the prefix `*claude-manager:<place>*` still works in `display-buffer-alist`. Verified by reviewing the diff.

## 4. Integrated verification

- [x] 4.1 Regenerate the screenshots with `docs/screenshots/render.el` under Xvfb and add one of `C-x b` or ibuffer with several sessions with a title. Verified with the new images in `docs/screenshots/`.
- [x] 4.2 Manual test in the user's Emacs with a local session and a remote one on `mac`: the buffer moves to `*claude-manager:<place>* <title>` as soon as Claude emits the title, does not change while the spinner spins, `r` changes it and emptying `r` returns it to the title. Verified by writing down the result in this task.
  - Result (2026-12-21, Claude Code 2.1.347 local and 2.1.353 on `mac`, separate daemon with its own registry):
    - Local (`emacs-claude-manager`): the buffer moved to `*claude-manager:emacs-claude-manager* Saludo en español` less than 1 s after the prompt; 6 titles received (spinner `◐`/`◑`/`✳`) and only 2 renames, one save per distinct title. `r prueba-manual` renamed the buffer and emptying `r` returned it to the title. On killing and resuming, Claude Code directly emitted the title of the conversation.
    - Remote (`/ssh:mac:/Users/hector/work/gw2`): the buffer moved to `*claude-manager:mac:gw2* Despedida en español`; 14 titles and one rename per distinct title.
    - Accepted limitation: a new session receives the generic title "Claude Code" before the first prompt, and is named that until Claude generates the real title.

## Workflow follow-up

- Archive the change when the reviewer has passed and the manual test is written down.
