# Spec Delta

## ADDED Requirements

### Requirement: No leftover drawing work
The terminal of a session SHALL show each Claude Code output as soon as Emacs reads it, and MUST NOT leave later work scheduled that redraws Emacs without new output, whether or not the session buffer is visible. The system MUST NOT change the behavior of eat terminals that are not claude-manager sessions.

#### Scenario: Output drawn when read
- **GIVEN** a live session
- **WHEN** Emacs reads an output from Claude Code
- **THEN** the session buffer already contains that output when the read ends
- **AND** no drawing work is left pending for that output

#### Scenario: Quiet session after an output
- **GIVEN** a live session that has just received an output
- **WHEN** several seconds pass without new output
- **THEN** the session terminal does not cause Emacs to redraw

#### Scenario: Session that is not visible
- **GIVEN** a live session whose buffer is not shown in any window
- **WHEN** Claude Code writes an output
- **THEN** the buffer is up to date and no drawing work is left pending

#### Scenario: Output spread over several reads
- **GIVEN** a live session
- **WHEN** a long output reaches Emacs in several chunks
- **THEN** the final content of the buffer is the same as if it had arrived whole

#### Scenario: Other terminals of the user
- **GIVEN** an eat terminal opened by the user outside claude-manager
- **WHEN** there are live claude-manager sessions
- **THEN** that terminal keeps the drawing timings configured by the user
