## ADDED Requirements

### Requirement: Checking nc does not block Emacs
Checking that the local `nc` supports Unix sockets SHALL be done in the background with an explicit time limit, as part of the operation shown in the row. The result for an `nc` already checked SHALL be reused while its file does not change.

#### Scenario: Local nc that does not answer
- **GIVEN** a local `nc` not checked before that hangs
- **WHEN** the user creates a local session
- **THEN** Emacs keeps responding and the row shows STARTING
- **AND** when the time limit runs out an error that names `nc` is shown, the row disappears and the `nc` process ends

#### Scenario: Cancel during the check
- **GIVEN** a local session being created whose `nc` is still being checked
- **WHEN** the user asks to kill it
- **THEN** the row disappears, the `nc` process ends and Claude Code is not launched

#### Scenario: Unusable nc when resuming a conversation in the background
- **GIVEN** a DEAD local session whose conversation is in the background and an `nc` without Unix socket support
- **WHEN** the user resumes it
- **THEN** the system shows an error that names `nc` and the session is still DEAD
- **AND** the background session is not stopped

## MODIFIED Requirements

### Requirement: Dependencies checked before launching
Before creating or resuming a session, the system SHALL check that all the external programs it needs are available, including an `nc` that supports Unix sockets. If any is missing, it MUST refuse with an error that names the missing ones, without launching Claude Code or saving anything in the registry. The system MUST NOT need `emacsclient` or the Emacs server.

#### Scenario: An external program is missing
- **GIVEN** that `jq` is not installed
- **WHEN** the user creates a session
- **THEN** the system shows an error that names `jq`
- **AND** no process is launched and no new row appears

#### Scenario: Resume without dependencies
- **GIVEN** a DEAD session and that `nc` is not installed
- **WHEN** the user resumes it
- **THEN** the system shows an error that names `nc` and the session is still DEAD

#### Scenario: Local nc without Unix socket support
- **GIVEN** a local `nc` that does not support Unix sockets
- **WHEN** the user creates a local session
- **THEN** the system shows an error that names `nc`
- **AND** Claude Code is not launched and no row is left in the panel

#### Scenario: Without emacsclient
- **GIVEN** that `emacsclient` is not installed and the Emacs server is not running
- **WHEN** the user creates a local session
- **THEN** the session is launched and its states update in the panel
- **AND** the Emacs server is still not running
