# Design

## Context

See proposal.md for the motivation. The code already separates symbols from text: states (`needs-permission`, `done`…) and steps (`starting`, `confirm`…) are symbols in English, and only `claude-manager-panel-state-label`, `claude-manager-panel--step-labels` and a few literals turn them into text. The registry does not store labels, and no code in the package decides anything by comparing a translated label.

Texts are literals next to the code that uses them. About 50 of them are in Spanish, in six files.

## Goals / Non-Goals

**Goals:**

- Every text the package writes is in English, with one term per concept.
- A test fails if Spanish text comes back.

**Non-Goals:**

- Localization or a language option.
- Changing when a message appears, what it names, or any behavior.
- Rewording texts that are already in English.

## Decisions

### Replace the literals in place

No message catalog. There is one language and no second one in sight, so a catalog would add indirection without a payoff. A `gettext`-style layer and a `claude-manager-language` option were rejected for the same reason: every new text would need two versions.

### No aliases for the old labels

The labels are not an API, and nothing stored depends on them. The README names the change in "Upgrading from an earlier version".

### Fixed vocabulary

| Concept | Term |
|---|---|
| retomar | resume |
| terminar (a session) | kill |
| terminar (a remote process), detener | end, stop |
| sesión en segundo plano | background session |
| llavero | keychain |
| rechazar (a question) | decline |

### Texts

`HOST`, `ID`, `DIR` and similar stand for the values the text already carries. Each keeps the same values as today; the order of format arguments may change only if the call changes with it.

| Where | Text |
|---|---|
| paused operation | `"NAME": QUESTION Press R in the panel to answer or k to cancel.` |
| operation in progress | `This session already has an operation in progress` |
| cancelled | `Operation cancelled` |
| pause expired | `The confirmation expired; the session was not resumed` |
| keychain prompt | `Keychain password for HOST: ` |
| keychain, wrong password | `Could not unlock the keychain of HOST with that password` |
| keychain, cancelled | `The keychain of HOST was not unlocked` |
| background question | `The conversation is still in the background (ID)[ on HOST]. Stop it and resume it here? ` |
| background refusal | `The conversation is still in the background[ on HOST]: open it with "claude attach ID"` |
| background stop failed | `Could not stop the background session ID[ on HOST]` |
| orphan question | `The conversation is still active on HOST. End it and resume it here? ` |
| orphan refusal | `The conversation is still active on HOST` |
| orphan end failed | `Could not end the active conversation on HOST` |
| invalid value | `Invalid value for WHAT: VALUE`, where WHAT is `host`, `user`, `port` or `id` |
| several hops | `Multi-hop paths are not supported: PATH` |
| other method | `Unsupported remote method: METHOD (only ssh)` |
| timeout | `HOST did not respond within N s` |
| ssh failed | `Could not run ssh on HOST: CAUSE` |
| invalid response | `Invalid response from HOST` |
| missing programs | `Missing programs on HOST: LIST` |
| `nc` without `-U` | `The nc of HOST does not support Unix sockets (-U)` |
| missing directory | `Directory DIR does not exist on HOST` |
| socket directory | `The socket directory ~/.cache/claude-manager of HOST is not usable (does it belong to another user?)` |
| not logged in | `Claude Code is not logged in on HOST` |
| invalid background id (log) | `claude-manager: invalid background session id: ID` |

Tooltips:

| Cell | Text |
|---|---|
| `PERMISSION` | `Waiting for your permission to use a tool` |
| `DONE` | `Finished its turn and waits for your next instruction` |
| `WORKING` | `Working` |
| `IDLE` | `Idle, with no turn in progress` |
| `DEAD` | `The session ended` |
| `DEAD (connection)` | `The session ended because the connection to the host was lost` |
| `STARTING` | `Starting the session` |
| `RESUMING` | `Resuming the session` |
| `STOPPING` | `Stopping what is still active of the conversation` |
| `CONFIRM` | `Waiting for your answer: press R to answer or k to cancel` |
| `Ctx` | `Context used: N%`, `Context used: no data yet` |
| `WT` | `Claude worktrees: count and size on disk`, then `the session is inside a worktree` and `the last computation failed, showing the last value` |
| `WT`, no value | `Computing the Claude worktrees`, `The last worktrees computation failed` |

Customization: `Ask`, `Stop without asking`, `Never stop`; `Lines per notch`, `Do not set any`; `Seconds`, `Do not batch`.

### Column widths stay

`PERMISSION` (10) fits in the 12 columns of `State`. `DEAD (connection)` has the same 17 characters as `MUERTA (conexión)`, so it is cut the same way as today, and its tooltip still explains it.

### A static test guards the language

One test reads every string literal of the package's `.el` files and fails on Spanish letters or punctuation (`áéíóúñ¿¡«»`) and on a short list of the old labels and frequent Spanish words. The tests of each text check the exact wording; this one catches a text nobody listed. Comments are not checked.

## Risks / Trade-offs

- [A Spanish text without accents escapes the static test] → The word list covers the old labels and common words, and the tables above are the checklist for review.
- [User configuration that matches the old text stops working] → The README's upgrade section lists the old and new labels.
- [Tests are edited in bulk and stop checking anything] → Only expected texts change. The number of tests must stay the same, plus the new ones, and no assertion is removed.
- [Deltas touch many requirements only to change labels] → They were generated from the current specs by replacing labels, so any other difference is an error.

## Migration Plan

The change ships in one release. Sessions that are already running are not affected, since the texts live only in Emacs. To roll back, revert the change; there is no data to migrate.
