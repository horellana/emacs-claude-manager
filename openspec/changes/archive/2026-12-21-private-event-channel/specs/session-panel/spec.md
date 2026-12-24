# Spec Delta

## MODIFIED Requirements

### Requirement: Dependencies checked before launching
Before creating or resuming a session, the system SHALL check that all the external programs it needs are available, including an `nc` that supports Unix sockets. If any is missing, it MUST refuse with an error that names the missing ones, without launching Claude Code or registering anything. The system MUST NOT need `emacsclient` or the Emacs server.

#### Scenario: An external program is missing
- **GIVEN** that `jq` is not installed
- **WHEN** the user creates a session
- **THEN** the system shows an error that names `jq`
- **AND** no process is launched and no new row appears

#### Scenario: Resume without dependencies
- **GIVEN** a MUERTA session and that `nc` is not installed
- **WHEN** the user resumes it
- **THEN** the system shows an error that names `nc` and the session is still MUERTA

#### Scenario: Local nc without Unix socket support
- **GIVEN** a local `nc` that does not support Unix sockets
- **WHEN** the user creates a local session
- **THEN** the system shows an error that names `nc`
- **AND** no process is launched and no new row appears

#### Scenario: Without emacsclient
- **GIVEN** that `emacsclient` is not installed and the Emacs server is not running
- **WHEN** the user creates a local session
- **THEN** the session is launched and its states update in the panel
- **AND** the Emacs server is still not running
