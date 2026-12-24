# Spec Delta

## ADDED Requirements

### Requirement: Cleanup of abandoned sockets in any language
The system SHALL delete the abandoned sockets of the channel directory whatever the language of the operating system's messages. It MUST keep any socket whose connection was not refused.

#### Scenario: System messages in Spanish
- **GIVEN** an Emacs whose system messages are in Spanish
- **AND** a socket abandoned in the channel directory by an Emacs that no longer exists
- **WHEN** the user creates the first session
- **THEN** the abandoned socket is deleted and the session launches normally

#### Scenario: Live socket with system messages in Spanish
- **GIVEN** an Emacs whose system messages are in Spanish
- **AND** the socket of another live Emacs in the channel directory
- **WHEN** the user creates the first session
- **THEN** the socket of the other Emacs is kept
