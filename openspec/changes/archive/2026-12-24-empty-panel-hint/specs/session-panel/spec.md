# Spec Delta

## ADDED Requirements

### Requirement: Hint in an empty panel
With no sessions, the panel SHALL say so and name the keys that create a session and that open the command menu, as they are bound at that moment. The hint MUST NOT behave as a row, and MUST disappear as soon as there is a session.

#### Scenario: First time
- **GIVEN** a user without any session
- **WHEN** they open the panel
- **THEN** it says that there are no sessions and which keys create one and show the commands

#### Scenario: Keys changed by the user
- **GIVEN** a user who bound the command that creates a session to another key
- **WHEN** they open the empty panel
- **THEN** the hint names that key

#### Scenario: First session
- **GIVEN** the panel showing the hint
- **WHEN** a session is created
- **THEN** the hint is replaced by the row of the session

#### Scenario: Last session forgotten
- **GIVEN** a panel with one session
- **WHEN** the user forgets it
- **THEN** the hint is shown

#### Scenario: Row command on the hint
- **GIVEN** the panel showing the hint
- **WHEN** the user presses a key that acts on a row
- **THEN** it answers the same as on a place without a session, and nothing changes
