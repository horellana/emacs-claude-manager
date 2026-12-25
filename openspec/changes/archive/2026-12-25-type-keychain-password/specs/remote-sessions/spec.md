## ADDED Requirements

### Requirement: Keychain password typed at launch
When a launch has a keychain password, the system SHALL type it in the terminal of the session at most once, only when the host asks for the password of the keychain, and before Claude Code starts. If the host does not ask within 30 seconds, the system SHALL forget it without typing it. The password MUST NOT travel through the event channel.

#### Scenario: The host asks for the password at launch
- **GIVEN** a launch with a correct password on a macOS host whose keychain is locked
- **WHEN** the host asks for the password of the keychain in the terminal
- **THEN** the system types it once and Claude Code starts authenticated
- **AND** the password is not seen in the terminal

#### Scenario: The host does not ask
- **GIVEN** a launch with a password on a host that shows no request for it
- **WHEN** 30 seconds pass
- **THEN** nothing has been typed in the terminal and nothing is typed if the request appears later

#### Scenario: The user answers first
- **GIVEN** a launch whose password has not been typed yet
- **WHEN** the user types in the terminal of the session
- **THEN** the system forgets the password and types nothing later

#### Scenario: The request appears again
- **GIVEN** a session whose password was already typed
- **WHEN** the same text of the request appears again in its terminal, for example written by Claude Code
- **THEN** nothing is typed

#### Scenario: The keychain cannot be unlocked at launch
- **GIVEN** a password that worked when it was checked
- **WHEN** the host refuses it at launch
- **THEN** Claude Code does not start, the terminal says that the keychain could not be unlocked, the row moves to DEAD and the password is forgotten
