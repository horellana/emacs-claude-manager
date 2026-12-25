## MODIFIED Requirements

### Requirement: Claude Code authentication on the remote
Before creating or resuming a remote session, the system SHALL check that Claude Code is logged in on the remote host. If the host needs a password to unlock the user's credentials (the macOS keychain), the system SHALL ask for it in the minibuffer with hidden input. The password MUST NOT appear in the arguments of any process, MUST NOT be written to disk and MUST NOT be shown in the terminal buffer. It may only be remembered in memory, with an expiry.

#### Scenario: Keychain already unlocked
- **GIVEN** a macOS host with the user's graphical session open and Claude Code logged in
- **WHEN** the user creates a session on that host
- **THEN** the session is launched without asking for any password

#### Scenario: Keychain locked
- **GIVEN** a macOS host whose keychain is locked
- **WHEN** the user creates a session on that host
- **THEN** the system asks for the host's password in the minibuffer without showing it
- **AND** with the correct password, the session is launched with Claude Code authenticated

#### Scenario: Wrong password
- **GIVEN** a macOS host whose keychain is locked
- **WHEN** the user types a wrong password
- **THEN** the system shows an error that names the host
- **AND** no process is launched, no new row appears and that password is not remembered

#### Scenario: Remembered password
- **GIVEN** the user typed a host's password correctly less than the expiry time ago
- **WHEN** they create or resume another session on that host with the keychain locked
- **THEN** the session is launched without asking for it again

#### Scenario: Claude Code not logged in on the remote
- **GIVEN** a host where Claude Code is not logged in and there is no keychain to unlock
- **WHEN** the user creates a session on that host
- **THEN** the system shows an error saying that Claude Code is not logged in on that host
- **AND** no process is launched and no new row appears

## ADDED Requirements

### Requirement: Keychain password typed at launch
At launch, the system SHALL type the keychain password in the terminal of the session at most once, only when the host asks for the password of the keychain, and before Claude Code starts. If the host does not ask within 30 seconds, the system SHALL forget it without typing it. The password MUST NOT travel through the event channel.

#### Scenario: The host asks for the password at launch
- **GIVEN** a launch with a correct password on a macOS host whose keychain is locked
- **WHEN** the host asks for the password of the keychain in the terminal
- **THEN** the system types it once and Claude Code starts authenticated
- **AND** the password is not seen in the terminal

#### Scenario: The host does not ask
- **GIVEN** a launch with a password on a host that shows no request for it
- **WHEN** 30 seconds pass
- **THEN** nothing has been typed in the terminal and nothing is typed if the request appears later

#### Scenario: The request appears again
- **GIVEN** a session whose password was already typed
- **WHEN** the same text of the request appears again in its terminal, for example written by Claude Code
- **THEN** nothing is typed

#### Scenario: The keychain cannot be unlocked at launch
- **GIVEN** a password that worked when it was checked
- **WHEN** the host refuses it at launch
- **THEN** Claude Code does not start, the terminal says that the keychain could not be unlocked, the row moves to DEAD and the password is forgotten
