## MODIFIED Requirements

### Requirement: Name of a session buffer
The name of a session buffer SHALL start with `*claude-manager:<place>*`, where `<place>` is the name of the session's directory, preceded by `<host>:` if it is remote. If a buffer with that name already exists, the system SHALL distinguish the new one with a suffix, without asking the user. The name MUST NOT depend on the current directory of Emacs, and MUST NOT be one that claude-code.el recognizes as its own buffer.

#### Scenario: Local session
- **WHEN** the user creates a session in `~/work/cv-maker`
- **THEN** its buffer is named `*claude-manager:cv-maker*`

#### Scenario: Remote session
- **WHEN** the user creates a session in `/ssh:mac:/Users/hector/work/synapse-platform`
- **THEN** its buffer is named `*claude-manager:mac:synapse-platform*`

#### Scenario: Two sessions in the same directory
- **GIVEN** a live session in `~/work/cv-maker`
- **WHEN** the user creates another session in the same directory
- **THEN** the new buffer has a different name that starts with `*claude-manager:cv-maker`
- **AND** the system does not ask the user for any name

## ADDED Requirements

### Requirement: The buffer follows the session name
When the session has a manual name or a generated title, its buffer SHALL be named `*claude-manager:<place>* <name>`, with the session name on a single line and truncated to a maximum length, and it SHALL be renamed every time that name changes, without affecting the Claude Code process. Without a manual name or a title, the buffer SHALL be named `*claude-manager:<place>*`.

#### Scenario: The buffer follows the generated title
- **GIVEN** a live session without a manual name in `/ssh:mac:/Users/hector/work/synapse-platform`
- **WHEN** Claude Code generates the title "Lentitud del CI en synapse"
- **THEN** its buffer is named `*claude-manager:mac:synapse-platform* Lentitud del CI en synapse`
- **AND** the Claude Code process is still alive and the terminal keeps working

#### Scenario: The buffer follows the manual name
- **GIVEN** a live session in `~/work/cv-maker` with the generated title "Fix parser"
- **WHEN** the user renames it to "diseño-estados"
- **THEN** its buffer is named `*claude-manager:cv-maker* diseño-estados`
- **WHEN** the user renames it with an empty text
- **THEN** its buffer is named `*claude-manager:cv-maker* Fix parser`

#### Scenario: Two sessions with the same name
- **GIVEN** a live session in `~/work/cv-maker` whose buffer is `*claude-manager:cv-maker* Fix parser`
- **WHEN** another session in the same directory also receives the title "Fix parser"
- **THEN** the two buffers have different names that start with `*claude-manager:cv-maker* Fix parser`
- **AND** the system does not ask the user for any name

#### Scenario: Long name or with newlines
- **GIVEN** a live session in `~/work/cv-maker`
- **WHEN** its name has newlines or exceeds the maximum length
- **THEN** the name of its buffer takes a single line and does not exceed `*claude-manager:cv-maker* ` plus the maximum length

#### Scenario: The user renamed the buffer by hand
- **GIVEN** a live session whose buffer the user renamed with `M-x rename-buffer`
- **WHEN** the session name changes
- **THEN** the buffer is renamed after the session name, like any other
