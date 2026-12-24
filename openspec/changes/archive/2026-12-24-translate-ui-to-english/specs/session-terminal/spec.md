# Spec Delta

## MODIFIED Requirements

### Requirement: Own keys of a session buffer
In a session buffer, `S-RET` SHALL insert a newline in Claude Code's input without sending it, and `C-g` SHALL send Esc to Claude Code. All other keys SHALL reach Claude Code as in the terminal.

#### Scenario: Newline with S-RET
- **GIVEN** the buffer of a live session with text typed in Claude Code's input
- **WHEN** the user presses `S-RET` and then types more text
- **THEN** the input contains both lines and has not been sent
- **AND** the session does not move to WORKING

#### Scenario: RET sends the input
- **GIVEN** the buffer of a live session with text typed in the input
- **WHEN** the user presses `RET`
- **THEN** Claude Code receives the prompt and the session moves to WORKING

#### Scenario: C-g sends Esc
- **GIVEN** a live session in WORKING whose buffer is selected
- **WHEN** the user presses `C-g`
- **THEN** Claude Code receives Esc and interrupts the turn

### Requirement: Wheel speed
The user SHALL be able to choose how many lines Claude Code scrolls per notch of the wheel in full-screen sessions, local and remote. The default SHALL be 3. The value SHALL be applied when a session is created or resumed, without modifying the global Claude Code configuration. A value that is not a positive integer SHALL be treated as not setting any speed.

#### Scenario: Default value
- **GIVEN** a user who has not configured the wheel speed
- **WHEN** they create a session and turn the wheel one notch over a conversation longer than the window
- **THEN** the conversation scrolls 3 lines

#### Scenario: Value chosen by the user
- **GIVEN** the wheel speed configured to 5
- **WHEN** the user creates a session
- **THEN** Claude Code receives speed 5 for that session

#### Scenario: Remote session
- **GIVEN** the wheel speed configured to 5
- **WHEN** the user creates a session in `/ssh:mac:/Users/hector/proyecto`
- **THEN** the Claude Code process on `mac` receives speed 5
- **AND** the global Claude Code configuration on `mac` does not change

#### Scenario: Resume a session
- **GIVEN** a DEAD session created with speed 3
- **WHEN** the user changes the speed to 5 and resumes the session
- **THEN** Claude Code receives speed 5

#### Scenario: No speed set
- **GIVEN** the wheel speed configured to `nil`
- **WHEN** the user creates a session
- **THEN** claude-manager does not pass any speed to Claude Code
- **AND** the one the user has in their Claude Code configuration applies, if any

#### Scenario: Invalid value
- **GIVEN** the wheel speed configured to `0`, `-1`, `1.5` or `"3"`
- **WHEN** the user creates a session
- **THEN** the session is launched without claude-manager passing any speed
