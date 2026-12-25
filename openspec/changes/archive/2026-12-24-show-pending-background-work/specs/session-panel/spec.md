# Spec Delta

## ADDED Requirements

### Requirement: Turn that ends with subagents still running
When a turn ends and Claude Code reports subagents or workflows still running, the session SHALL be in WORKING, since Claude Code goes on by itself when they end, and MUST NOT count as finished in the indicator. The row SHALL update the title and the context used as at the end of any turn.

#### Scenario: Subagent still running
- **GIVEN** a session in WORKING
- **WHEN** its turn ends with a subagent still running
- **THEN** the session stays in WORKING, also if the user is looking at it
- **AND** the context column shows the percentage of that turn

#### Scenario: Claude Code finishes afterwards
- **GIVEN** the session of the previous scenario
- **WHEN** the subagent ends, Claude Code goes on and its turn ends with nothing running
- **THEN** the session moves to DONE, without having gone through DONE before

#### Scenario: Claude Code does not go on
- **GIVEN** a session in WORKING whose subagents ended
- **WHEN** Claude Code reports that it has been idle
- **THEN** the session moves to DONE, or to IDLE if the user is looking at it

### Requirement: Turn that ends with commands still running
When a turn ends and Claude Code reports other tasks still running, such as commands, the session SHALL move to DONE or IDLE as at the end of any turn, and the state cell SHALL also show how many there are, with an explanation in its tooltip. The mark MUST NOT change the order, the color or what the indicator counts.

#### Scenario: Command still running
- **GIVEN** a session in WORKING that the user is not looking at
- **WHEN** its turn ends with one command still running
- **THEN** the row shows `DONE +1`
- **AND** its tooltip says that a background task is still running

#### Scenario: The user looks at the session
- **GIVEN** a row with `DONE +1`
- **WHEN** the user visits the session
- **THEN** the row shows `IDLE +1`

#### Scenario: The command ends
- **GIVEN** a row with `DONE +1`
- **WHEN** the command ends, Claude Code goes on and its turn ends with nothing running
- **THEN** the row shows `WORKING` and then `DONE`

#### Scenario: Claude Code does not report it
- **GIVEN** a Claude Code version that does not say what is still running, or says it in a way that is not understood
- **WHEN** a turn ends
- **THEN** the session moves to DONE or IDLE as always

#### Scenario: Subagent and command at once
- **WHEN** a turn ends with a subagent and a command still running
- **THEN** the row shows `WORKING`, without a number

## MODIFIED Requirements

### Requirement: Observable state of each session
The system SHALL keep for each session one of these states: PERMISSION, DONE, WORKING, IDLE or DEAD, derived from the Claude Code events and from the process, and reflect it in the panel within at most 1 second of the event. A session MUST stay in PERMISSION while any permission dialog of its main conversation or of its subagents is waiting, as far as Claude Code lets it be known.

#### Scenario: The user sends a prompt
- **WHEN** the user sends a prompt to a session
- **THEN** the session moves to WORKING

#### Scenario: Claude asks for permission for a tool
- **GIVEN** a session in WORKING
- **WHEN** Claude Code asks the user for permission to continue
- **THEN** the session moves to PERMISSION

#### Scenario: The user grants the permission
- **GIVEN** a session in PERMISSION
- **WHEN** the user answers and Claude Code continues working
- **THEN** the session goes back to WORKING within at most 1 second, without waiting for the tool to finish

#### Scenario: The user rejects the permission
- **GIVEN** a session in PERMISSION
- **WHEN** the user rejects the permission request
- **THEN** the session moves to IDLE

#### Scenario: The user interrupts Claude
- **GIVEN** a session in WORKING
- **WHEN** the user interrupts the turn (Esc)
- **THEN** the session moves to IDLE

#### Scenario: The turn ends because of an error
- **GIVEN** a session in WORKING
- **WHEN** the Claude Code turn ends because of an API error
- **THEN** the session moves to DONE

#### Scenario: Claude finishes its turn
- **GIVEN** a session in WORKING
- **WHEN** Claude Code finishes responding
- **THEN** the session moves to DONE

#### Scenario: The user has already seen the result
- **GIVEN** a session in DONE
- **WHEN** the user visits the buffer of that session
- **THEN** the session moves to IDLE

#### Scenario: Claude finishes with the buffer in view
- **GIVEN** a session in WORKING whose buffer is in the selected window
- **WHEN** Claude Code finishes responding
- **THEN** the session moves directly to IDLE

#### Scenario: Claude Code announces the end of the session but the process is still alive
- **GIVEN** a live session
- **WHEN** Claude Code emits a session end (for example when clearing or resuming another conversation inside the same process) and the process keeps running
- **THEN** the session does not move to DEAD and keeps showing its states in the same row

#### Scenario: The user clears the conversation
- **GIVEN** a live session
- **WHEN** the user runs `/clear` in that session
- **THEN** the session does not move to DEAD and keeps showing its states in the same row

#### Scenario: Newly created session
- **WHEN** a session is created and has not received any prompt yet
- **THEN** the session is in IDLE

#### Scenario: The process ends
- **WHEN** the Claude Code process of a session ends for any reason
- **THEN** the session moves to DEAD

#### Scenario: Keys that do not answer the dialog
- **GIVEN** a session in PERMISSION
- **WHEN** the user moves through the options or types text without answering
- **THEN** the session stays in PERMISSION

#### Scenario: A subagent works while the main conversation waits
- **GIVEN** a session in PERMISSION because of the main conversation
- **WHEN** a subagent starts or finishes using tools
- **THEN** the session stays in PERMISSION

#### Scenario: The turn ends while a subagent waits
- **GIVEN** a session in PERMISSION because of a background subagent
- **WHEN** the turn of the main conversation ends
- **THEN** the session stays in PERMISSION

#### Scenario: Two permissions waiting
- **GIVEN** two subagents waiting for a permission each
- **WHEN** the user grants the first one and that subagent finishes its tool
- **THEN** the session stays in PERMISSION until the second one is answered

#### Scenario: The waiting subagent ends
- **GIVEN** a session in PERMISSION only because of a subagent, whose main turn already ended without anything else in the background
- **WHEN** the subagent ends without the permission having been granted
- **THEN** the session leaves PERMISSION: to WORKING if Claude Code had said that the subagent was still running, and to DONE otherwise

#### Scenario: Claude Code does not set the terminal title
- **GIVEN** a session in PERMISSION whose terminal title never changes
- **WHEN** the user grants the permission
- **THEN** the session goes back to WORKING when the tool finishes
