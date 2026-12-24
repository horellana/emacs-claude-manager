## MODIFIED Requirements

### Requirement: Automatic name with priority for the manual name
The name of a session SHALL be, in order of priority: the name the user gave it; if there is none, the title Claude Code generated for the conversation; if there is none, the name of the launch directory. The generated title SHALL be taken from the terminal title Claude Code emits, without its leading status mark, as soon as it arrives and while the session is alive, local or remote; the transcript title SHALL be used as a fallback. An empty title MUST NOT replace the previous one.

#### Scenario: New session without a title yet
- **WHEN** a session is created in `~/Projects/cv-maker`
- **THEN** its name is `cv-maker`

#### Scenario: Claude generates a title
- **GIVEN** a session without a manual name
- **WHEN** Claude Code generates a title for the conversation
- **THEN** the session name becomes that title

#### Scenario: The title arrives through the terminal before the end of the turn
- **GIVEN** a live session without a manual name, in TRABAJANDO
- **WHEN** Claude Code emits the terminal title "◑ Lentitud del CI en synapse"
- **THEN** the session name becomes "Lentitud del CI en synapse" without waiting for the turn to end

#### Scenario: Remote session
- **GIVEN** a live session without a manual name in `/ssh:mac:/Users/hector/work/synapse-platform`
- **WHEN** Claude Code emits the terminal title "✳ Lentitud del CI en synapse"
- **THEN** the session name becomes "Lentitud del CI en synapse"

#### Scenario: Only the status mark changes
- **GIVEN** a session whose name is "Lentitud del CI en synapse"
- **WHEN** Claude Code emits "◐ Lentitud del CI en synapse" and then "✳ Lentitud del CI en synapse"
- **THEN** the session name does not change and the saved registry is not written again

#### Scenario: Empty terminal title
- **GIVEN** a session whose name is "Fix parser"
- **WHEN** Claude Code emits a terminal title that is empty or made up only of the status mark
- **THEN** the session name is still "Fix parser"

#### Scenario: The user renames the session
- **WHEN** the user renames a session to "diseño-estados"
- **THEN** its name is "diseño-estados"
- **AND** it stays that way even if Claude Code generates or changes its title

#### Scenario: The user removes the manual name
- **GIVEN** a session renamed to "diseño-estados" whose generated title is "Fix parser"
- **WHEN** the user renames it with an empty text
- **THEN** its name is "Fix parser" again

#### Scenario: Title generated while there was a manual name
- **GIVEN** a live session renamed to "diseño-estados" and without a generated title
- **WHEN** Claude Code emits the terminal title "✳ Fix parser" and then the user renames it with an empty text
- **THEN** its name becomes "Fix parser"

#### Scenario: The automatic title is not available
- **GIVEN** a session without a manual name
- **WHEN** the Claude Code title cannot be obtained
- **THEN** the session keeps the name of the directory and the panel keeps working
