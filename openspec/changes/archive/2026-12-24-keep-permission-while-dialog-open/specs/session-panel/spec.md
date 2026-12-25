# Spec Delta

## ADDED Requirements

### Requirement: An open dialog is never hidden by other tools
While the terminal title of a session says that a dialog is open, the start or the end of other tools, of the same conversation or of a subagent, MUST NOT take the session out of PERMISSION.

#### Scenario: Another tool of the same conversation ends
- **GIVEN** a session in PERMISSION, whose title says that a dialog is open, and a second tool of the same conversation running
- **WHEN** the second tool ends, also after Claude Code sent its reminder
- **THEN** the session stays in PERMISSION

#### Scenario: Another tool of the same conversation starts
- **GIVEN** a session in PERMISSION whose title says that a dialog is open
- **WHEN** the same conversation starts another tool, or one fails
- **THEN** the session stays in PERMISSION

#### Scenario: The dialog is answered
- **GIVEN** the session of the previous scenarios
- **WHEN** the user answers and the title says that Claude Code is working
- **THEN** the session goes back to WORKING within at most 1 second

### Requirement: Forms of MCP servers
When an MCP server asks the user to fill in a form or to open an address, the session SHALL move to PERMISSION, and SHALL leave it when the user answers or closes the request.

#### Scenario: Form opened
- **GIVEN** a session in WORKING
- **WHEN** an MCP server opens a form
- **THEN** the session moves to PERMISSION within at most 1 second

#### Scenario: Form answered or closed
- **GIVEN** a session in PERMISSION because of a form
- **WHEN** the user accepts it, declines it or closes it
- **THEN** the session goes back to WORKING

#### Scenario: Form of a background subagent
- **GIVEN** a form opened by a subagent while the main conversation was still working
- **WHEN** the turn of the main conversation ends
- **THEN** the session stays in PERMISSION until the form is answered or closed

#### Scenario: Only the reminder arrives
- **GIVEN** a session in WORKING
- **WHEN** Claude Code only reminds that a form or an address request is waiting
- **THEN** the session moves to PERMISSION

#### Scenario: The answer is left to the user
- **WHEN** Claude Code runs the hook of a form
- **THEN** the hook answers nothing and Claude Code shows the form
