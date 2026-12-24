# Spec Delta

## ADDED Requirements

### Requirement: Go to the next session that needs the user
The system SHALL offer a command, usable from any buffer and with a key in the panel, that shows the next session waiting for an answer or finished without having been looked at, in the order of the panel. Repeating it SHALL go through all of them before returning to one already visited. The system MUST NOT set a global key for it.

#### Scenario: From another buffer
- **GIVEN** a session in PERMISSION, another in DONE and a user editing a file
- **WHEN** the user runs the command
- **THEN** the terminal of the session in PERMISSION is shown in the selected window

#### Scenario: Go through all of them
- **GIVEN** a session in PERMISSION that the user does not answer and two in DONE
- **WHEN** the user runs the command four times
- **THEN** it shows the one in PERMISSION, each of the two in DONE, and again the one in PERMISSION

#### Scenario: A session asks again
- **GIVEN** a session in PERMISSION already visited, which was answered and asks for another permission, and another in PERMISSION already visited and not answered
- **WHEN** the user runs the command from another buffer
- **THEN** the one that asks again is shown

#### Scenario: Paused operation
- **GIVEN** a session in CONFIRM and no other that needs the user
- **WHEN** the user runs the command
- **THEN** the panel is shown with the cursor on its row

#### Scenario: Nothing pending
- **GIVEN** no session that needs the user
- **WHEN** the user runs the command
- **THEN** a message says so and the window does not change

#### Scenario: Only the current one
- **GIVEN** a user in the terminal of the only session that needs them
- **WHEN** they run the command
- **THEN** a message says that no other session needs them and the window does not change

#### Scenario: From the panel
- **WHEN** the user presses the key of the command in the panel
- **THEN** the next session is shown, whatever the row of the cursor, and the menu of commands lists that key
