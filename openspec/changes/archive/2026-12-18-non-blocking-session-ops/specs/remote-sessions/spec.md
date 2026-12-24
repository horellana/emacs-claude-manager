## MODIFIED Requirements

### Requirement: Emacs does not block with remote sessions
Receiving events from remote sessions, reading their title, computing their worktrees, redrawing the panel, creating, resuming and killing remote sessions, and unlocking the keychain MUST NOT do synchronous I/O with the remote host. Every call to the host MUST have an explicit time limit and, when it runs out or is cancelled, MUST end its local processes.

#### Scenario: Slow host while reading the title
- **GIVEN** a remote session whose host takes several seconds to respond
- **WHEN** Claude Code finishes a turn and its title is read
- **THEN** the user can keep editing in another buffer without perceptible pauses

#### Scenario: Slow host while computing worktrees
- **GIVEN** a remote session whose host takes several seconds to respond
- **WHEN** the worktrees of its repo are computed
- **THEN** the user can keep editing in another buffer without perceptible pauses

#### Scenario: Slow host when resuming
- **GIVEN** a MUERTA remote session whose host takes several seconds to respond to the preflight
- **WHEN** the user resumes it
- **THEN** the command returns instantly and the user can keep editing in another buffer without perceptible pauses until the session is launched or fails

#### Scenario: Slow host when creating
- **GIVEN** a host that takes several seconds to respond
- **WHEN** the user creates a session on that host
- **THEN** the command returns instantly and the user can keep editing in another buffer without perceptible pauses

#### Scenario: Wait for a session that was just killed to end
- **GIVEN** a remote session that the user has just killed and whose process is still alive on the host
- **WHEN** the user resumes it within the grace period
- **THEN** the system rechecks the host with timers until the process ends or the period runs out, without blocking Emacs

#### Scenario: Cancel a remote operation
- **GIVEN** a remote operation in progress with a live ssh
- **WHEN** the user cancels it
- **THEN** the ssh and its local child processes end

## ADDED Requirements

### Requirement: Keychain password requested when answering
When a remote operation finds that the host's keychain is locked and there is no remembered password, the operation SHALL pause in CONFIRMAR. The password SHALL be requested in the minibuffer with hidden input only when the user answers on that row, and its verification MUST NOT block Emacs.

#### Scenario: Keychain locked when resuming
- **GIVEN** a MUERTA remote session on a macOS host with the keychain locked and no remembered password
- **WHEN** the user resumes it
- **THEN** the row moves to CONFIRMAR without opening the minibuffer
- **AND** pressing the resume key on the row asks for the password with hidden input and, if it is correct, the session is launched

#### Scenario: Remembered password
- **GIVEN** a remembered and still valid password for the host
- **WHEN** the user creates or resumes a session on that host with the keychain locked
- **THEN** the operation does not pause and the session is launched without asking for it again
