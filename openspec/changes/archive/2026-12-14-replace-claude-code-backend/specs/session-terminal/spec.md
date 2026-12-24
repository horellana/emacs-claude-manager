# Spec Delta

## Purpose

Defines the Emacs terminal where each Claude Code session runs, local or remote: that Claude Code draws in exactly the space the window gives it, the buffer's own keys and how that buffer is named.

## ADDED Requirements

### Requirement: Terminal size equal to the window size
The number of rows and columns seen by the Claude Code process SHALL be equal to that of the Emacs terminal that draws it, and this terminal SHALL adjust to the window that shows the session buffer, also when only the height changes. In a remote session, the size SHALL reach the process on the remote host. When a session's buffer is not shown in any window, the process MAY keep the last size.

#### Scenario: Change only the height of the window
- **GIVEN** a live session shown in a window
- **WHEN** the user splits the window horizontally or joins it again, without changing its width
- **THEN** the Claude Code process sees the new number of rows
- **AND** the number of rows the process sees is equal to that of the Emacs terminal

#### Scenario: Remote session
- **GIVEN** a live session in `/ssh:mac:/Users/hector/proyecto` shown in a window
- **WHEN** the height or width of that window changes
- **THEN** the Claude Code process on `mac` sees the same rows and columns as the Emacs terminal

#### Scenario: First time a session created without being shown is shown
- **GIVEN** a session created from the panel whose buffer has not been shown yet
- **WHEN** the user opens its buffer in a window
- **THEN** the Claude Code process sees the size of that window, without the user having to resize it

#### Scenario: The status line stays visible
- **GIVEN** a session shown in a window
- **WHEN** Claude Code draws its input and the status line below it
- **THEN** both are inside the window, in the last rows

### Requirement: Own keys of a session buffer
In a session buffer, `S-RET` SHALL insert a newline in Claude Code's input without sending it, and `C-g` SHALL send Esc to Claude Code. All other keys SHALL reach Claude Code as in the terminal.

#### Scenario: Newline with S-RET
- **GIVEN** the buffer of a live session with text typed in Claude Code's input
- **WHEN** the user presses `S-RET` and then types more text
- **THEN** the input contains both lines and has not been sent
- **AND** the session does not move to TRABAJANDO

#### Scenario: RET sends the input
- **GIVEN** the buffer of a live session with text typed in the input
- **WHEN** the user presses `RET`
- **THEN** Claude Code receives the prompt and the session moves to TRABAJANDO

#### Scenario: C-g sends Esc
- **GIVEN** a live session in TRABAJANDO whose buffer is selected
- **WHEN** the user presses `C-g`
- **THEN** Claude Code receives Esc and interrupts the turn

### Requirement: Name of a session buffer
The name of a session buffer SHALL be `*claude-manager:<place>*`, where `<place>` is the name of the session's directory, preceded by `<host>:` if it is remote. If a buffer with that name already exists, the system SHALL distinguish the new one with a suffix, without asking the user. The name MUST NOT depend on the current directory of Emacs, and MUST NOT be one that claude-code.el recognizes as its own buffer.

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

### Requirement: Terminal without dependency on claude-code.el
The system SHALL create, show and end the terminal of each session without needing the claude-code.el package. Sessions created by claude-manager MUST NOT be affected by the configuration or state of claude-code.el if the user has it installed.

#### Scenario: Emacs without claude-code.el
- **GIVEN** an Emacs with claude-manager and eat, without claude-code.el installed
- **WHEN** the user creates, opens, kills and resumes a session
- **THEN** everything works the same as with claude-code.el installed

#### Scenario: claude-code.el installed and in use
- **GIVEN** claude-code.el installed with `claude-code-optimize-window-resize` enabled and a claude-code.el session open
- **WHEN** the user changes only the height of the window of a claude-manager session
- **THEN** the process of that session sees the new number of rows

### Requirement: Complete terminal history
The terminal of a session SHALL keep everything Claude Code has written since it started, without discarding old lines, as long as the buffer exists.

#### Scenario: Long conversation
- **GIVEN** a session whose output is several times the height of the window
- **WHEN** the user scrolls up to the beginning of the buffer
- **THEN** they see the first Claude Code output of that session
