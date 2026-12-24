# Spec Delta

## MODIFIED Requirements

### Requirement: Remote session events
The hook events of a remote session SHALL reach the local Emacs and produce the same states and times as in a local session. The return channel MUST be accessible only to the user on the remote host and MUST exist only while the session lasts. What the channel exposes on the host MUST be the system's own event channel, never the Emacs server.

#### Scenario: Claude finishes its turn on the remote
- **GIVEN** a remote session in TRABAJANDO
- **WHEN** Claude Code finishes responding on the remote host
- **THEN** within at most 1 second the session moves to TERMINÓ in the local panel

#### Scenario: Claude asks for permission on the remote
- **GIVEN** a remote session in TRABAJANDO
- **WHEN** Claude Code asks for permission for a tool
- **THEN** the session moves to NECESITA-PERMISO and appears first in the panel

#### Scenario: Another user on the remote
- **GIVEN** a live remote session
- **WHEN** another user of the remote host tries to connect to that session's event channel
- **THEN** the remote operating system denies access

#### Scenario: Two sessions on the same host
- **GIVEN** two live remote sessions on the same host and the same directory
- **WHEN** each one generates events
- **THEN** each event changes only the state of its own session

#### Scenario: Channel from a previous run
- **GIVEN** a remote session whose previous connection dropped, leaving remains of its channel on the remote
- **WHEN** the user resumes it
- **THEN** the session is launched and its events reach the panel

#### Scenario: A process on the host tries to execute code in Emacs
- **GIVEN** a live remote session
- **WHEN** a process of the same user on the host sends Lisp or a `server.el` protocol message through the forwarded channel
- **THEN** the local Emacs evaluates nothing and the connection is closed
