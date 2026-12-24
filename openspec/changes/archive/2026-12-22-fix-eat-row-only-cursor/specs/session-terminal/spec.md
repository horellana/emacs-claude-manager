# Spec Delta

## ADDED Requirements

### Requirement: Cursor position with only the row
When Claude Code moves the cursor giving only the row, the session terminal SHALL take it to the first column of that row, in local and remote sessions and regardless of how the output arrives split. The system MUST NOT change the behavior of eat terminals that are not claude-manager sessions.

#### Scenario: Program that moves the cursor giving only the row
- **GIVEN** a live session whose terminal has at least 50 rows
- **WHEN** Claude Code moves the cursor to row 50 without giving the column and writes a text
- **THEN** the text appears in row 50, from the first column
- **AND** the other rows do not change

#### Scenario: Sequence split between two reads
- **GIVEN** a live session
- **WHEN** the command to move the cursor reaches Emacs split into two chunks
- **THEN** the text appears in the same position as if it had arrived whole

#### Scenario: Other terminals of the user
- **GIVEN** an eat terminal opened by the user outside claude-manager
- **WHEN** there are live claude-manager sessions
- **THEN** that terminal processes its output the same as without claude-manager
