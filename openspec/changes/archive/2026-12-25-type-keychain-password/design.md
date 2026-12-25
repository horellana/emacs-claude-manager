## Context

Measured on macOS 27.2.1 through `ssh -tt`, with a throwaway keychain:

| Case | Result |
|---|---|
| Right password | unlocked, exit 0 |
| Wrong, empty, or Ctrl-D | error text, exit 51, locked |
| Ctrl-C | exit 130, locked |
| Sent as soon as the prompt is read | 15 of 15 unlocked, never echoed |
| Sent before the prompt | echoed on the screen, and discarded: `security` keeps waiting |
| Keychain already open | asks anyway |
| stdout and stderr to `/dev/null` | the prompt is still shown: it goes to the terminal |

The prompt is `password to unlock NAME: `, where NAME is the path given, or `default` without one (read from the strings of the binary).

## Goals / Non-Goals

**Goals:**
- No secret in the event channel, in an argument, in a file, in a message or on the screen.
- Emacs types the password at most once, and only to `security`.
- Repeatable tests without a Mac, and one with a Mac that does not touch the user's keychain.

**Non-Goals:**
- Changing when the password is asked, remembered or checked.
- Protecting the password from the remote host itself, which must see it to unlock the keychain.

## Decisions

### D1. Emacs types on the prompt, never before
The backend watches the raw output of the process for `password to unlock …: ` at the end of what was read, joining the reads, and then sends the password and a carriage return. Typing after a delay was rejected: what arrives before the prompt is echoed and lost.

### D2. The script turns echo off first
`stty -echo` runs before `security` and `stty echo` after it. `security` already hides what is typed, but only from the moment it asks; this closes the gap for whatever reaches the terminal earlier. The trap that already runs on exit does not need to restore it: the terminal ends with the script.

### D3. One attempt, and `claude` never starts with it pending
The answer is forgotten when it is sent, when the terminal sends any other input, when 30 seconds pass (the connection has 10), or when the process ends. The script exits 3 if `security` fails, and `security` asks even when the keychain is open, so when `claude` starts the answer has been used. If Emacs did not recognise the prompt, the user had to type the password, and that input drops the answer. The replies of the terminal to queries count as input too: `claude` queries the terminal when it starts, and if the login shell of the host does it, the user types the password. Otherwise text shown by `claude` could imitate the prompt and receive the password. The check with `claude auth status` stays after it. The output of `security` is not redirected, so its own error is seen above ours.

When the time runs out the launch is left at the prompt: the user can type the password in the terminal or kill the session. Killing it was rejected because it would end slow but healthy logins.

### D4. An optional operation of the backend
`claude-manager-host-answer-prompt HANDLE REGEXP TEXT SECONDS` is a generic with a default method that does nothing, so a backend set by the user keeps working: its user sees the prompt and types. The backend, not the core, knows the process and its filter. The text is sent straight to the process, not through the terminal emulator, so it is not kept as input.

### D5. The password operation is removed, without a new protocol version
The only sender of that message was the launch script, which the same Emacs sends with each launch, so no older sender can remain. Events keep `v` 1. A `password` message is now an unknown operation: discarded, closed, no answer.

### D6. A password with control characters is refused
A terminal gives them a meaning (erase, interrupt). The answer would be another password, so it ends with the same error as a wrong one, before contacting the host.

### D7. Tests
The fake `security` asks on the terminal like the real one: prompt, no echo, what came before discarded, exit 51 on a mismatch. The optional real test (`CLAUDE_MANAGER_TEST_SSH_HOST`) creates a keychain with an invented password in a temporary directory of the host, runs the production launch with a `security` wrapper that names that keychain and a fake `claude`, and deletes it at the end, also after a failure. It never names nor unlocks the default keychain, and checks that the keychain list did not change.

## Risks / Trade-offs

- [Apple changes the prompt] → the password is not typed and the user sees the prompt in the terminal; the real test detects it.
- [The login shell of the host prints the prompt text itself] → it would receive the password. That shell belongs to the account whose password it is.
- [The prompt line stays on the screen] → accepted; it holds no secret.

## Migration Plan

Nothing to migrate: passwords are never stored. Going back is reverting the change.

## Open Questions

None.
