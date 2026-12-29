# Spec Delta

## MODIFIED Requirements

### Requirement: Kill and forget sessions
The user SHALL be able to kill a live session from the panel and SHALL be able to delete a DEAD session from the registry. Both actions MUST ask for confirmation. Forgetting a session SHALL also kill its terminal buffer, if it still exists and has not been put to another use.

#### Scenario: Kill a live session
- **WHEN** the user asks to kill a live session and confirms
- **THEN** the Claude Code process ends and the session moves to DEAD

#### Scenario: Forget a dead session
- **WHEN** the user asks to delete a DEAD session and confirms
- **THEN** the session disappears from the panel and the registry

#### Scenario: Forget a dead session with a buffer
- **GIVEN** a DEAD session whose terminal buffer still exists
- **WHEN** the user asks to delete it and confirms
- **THEN** that buffer no longer exists

#### Scenario: Forget a dead session whose buffer has another use
- **GIVEN** a DEAD session in whose buffer the user started another program or another major mode
- **WHEN** the user asks to delete the session and confirms
- **THEN** the session is deleted and that buffer is not touched

#### Scenario: The user cancels
- **WHEN** the user asks to kill a session and does not confirm
- **THEN** the session stays the same

### Requirement: Single-key commands
The panel SHALL offer magit-style single-key commands: open the session buffer, create, rename, edit tags, kill, resume, refresh, move between rows and show a menu with all the available commands.

#### Scenario: Open a session
- **WHEN** the user presses the open key on the row of a live session
- **THEN** the terminal buffer of that session is shown

#### Scenario: Open a dead session with a buffer
- **GIVEN** a DEAD session whose terminal buffer still exists
- **WHEN** the user presses the open key on its row
- **THEN** that buffer is shown and the session is not resumed

#### Scenario: Open a dead session without a buffer
- **GIVEN** a DEAD session without a terminal buffer
- **WHEN** the user presses the open key on its row
- **THEN** a message says that the session is dead and which key resumes it

#### Scenario: Open a dead session whose buffer has another use
- **GIVEN** a DEAD session in whose buffer the user started another program or another major mode
- **WHEN** the user presses the open key on its row
- **THEN** the message is the same as without a buffer

#### Scenario: Help menu
- **WHEN** the user presses the help key in the panel
- **THEN** a menu is shown with all the panel commands and their keys
