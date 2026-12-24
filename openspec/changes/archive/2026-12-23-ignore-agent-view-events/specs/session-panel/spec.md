# Spec Delta

## ADDED Requirements

### Requirement: Agents from the agent view do not affect the row
The events of an agent launched from the Claude Code agent view, opened in a session's terminal, MUST NOT change the state, the title or the saved conversation of that session, whether local or remote. The session SHALL keep updating its row when the user goes back to it. If it cannot be known whether an event comes from one of those agents, it SHALL be applied.

#### Scenario: Launch an agent from the view
- **GIVEN** a live session whose user opened the agent view with `←`
- **WHEN** the user launches a new agent there, and the agent works and finishes
- **THEN** its events do not change the state of the row or its saved conversation

#### Scenario: Go back to the session after launching an agent
- **GIVEN** a session from whose agent view an agent was launched
- **WHEN** the user goes back to the session, sends a message and Claude Code finishes responding
- **THEN** the row goes through TRABAJANDO and ends in TERMINÓ or ESPERA
- **AND** the saved conversation is that of the session and not that of the agent

#### Scenario: Resume after launching an agent
- **GIVEN** a session from whose agent view an agent was launched and which later died
- **WHEN** the user resumes it
- **THEN** the conversation of the session opens and not that of the agent

#### Scenario: Only one of the signals indicates an agent
- **GIVEN** a background session whose data marks it as an agent in one field but not in the other
- **WHEN** Claude Code emits an event
- **THEN** the event reaches the panel
