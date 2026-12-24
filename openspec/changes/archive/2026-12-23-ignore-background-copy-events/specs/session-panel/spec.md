# Spec Delta

## ADDED Requirements

### Requirement: Forks do not affect the row
The events of a background fork, such as the one `/fork` creates, MUST NOT change the state, the title or the saved conversation of the session it came from, whether local or remote. Conversation changes inside the session's terminal SHALL keep updating the row, also when Claude Code runs that conversation in the background. If it cannot be known whether an event comes from a fork, it SHALL be applied.

#### Scenario: Fork and continue in the original
- **GIVEN** a live session in ESPERA whose user runs `/fork` with a message
- **WHEN** the fork works and finishes in the background
- **THEN** the row keeps its state and its title

#### Scenario: Resume after forking
- **GIVEN** a session whose user ran `/fork` and which later died without more messages
- **WHEN** the user resumes it
- **THEN** the original conversation opens and not the fork

#### Scenario: Go back from the agent view
- **GIVEN** a live session whose user opened the agent view with `←`, which moves it to the background, and went back to it in the same terminal
- **WHEN** the user sends a message and Claude Code finishes responding
- **THEN** the row goes through TRABAJANDO and ends in TERMINÓ or ESPERA
- **AND** the saved conversation is the one in the terminal

#### Scenario: Move to the background with a message
- **GIVEN** a session that the user moved to the background with `/background` and a message
- **WHEN** the copy works and finishes
- **THEN** the row is still in MUERTA
- **AND** when resuming it, the system finds the copy and offers to stop it if it is still in the background

#### Scenario: Clear the conversation
- **GIVEN** a live session
- **WHEN** the user runs `/clear` and sends a message
- **THEN** the saved conversation becomes the new one

#### Scenario: Unreadable background session data
- **GIVEN** a background session whose `state.json` does not exist or cannot be read
- **WHEN** Claude Code emits an event
- **THEN** the event reaches the panel

#### Scenario: Emacs opened from a fork
- **GIVEN** an Emacs whose environment has the `CLAUDE_JOB_DIR` variable of a fork
- **WHEN** the user creates a local session and Claude Code finishes responding
- **THEN** the session's events reach the panel
