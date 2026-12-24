# Spec Delta

## ADDED Requirements

### Requirement: Functions set by the user are kept
The system SHALL use the function the user chose for the text of the name column and for making the terminal backend, whether it was set before or after loading the package, and MUST NOT replace it when it is loaded or started.

#### Scenario: Name function set before opening the panel
- **GIVEN** a user who set their own function for the name column in their configuration
- **WHEN** they open the panel for the first time
- **THEN** the name column shows what that function returns

#### Scenario: Backend function set before loading the terminal
- **GIVEN** a user who set their own backend function before the default terminal was loaded
- **WHEN** the default terminal is loaded
- **THEN** new sessions are still made by the user's function

#### Scenario: Nothing set
- **WHEN** a user without any of these settings opens the panel and creates a session
- **THEN** the name column shows the manual name, the title or the directory name, and the session runs in the default terminal
