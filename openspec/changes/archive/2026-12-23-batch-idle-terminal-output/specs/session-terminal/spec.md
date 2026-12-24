# Spec Delta

## MODIFIED Requirements

### Requirement: No leftover drawing work
The terminal of a session SHALL show each Claude Code output as soon as Emacs reads it or, if it is idle, together with the others of the same batching interval. It MUST NOT leave later work scheduled that redraws Emacs without new output, whether or not the session buffer is visible. The system MUST NOT change the behavior of eat terminals that are not claude-manager sessions.

#### Scenario: Output drawn when read
- **GIVEN** a live session that the user is interacting with, or with batching disabled
- **WHEN** Emacs reads an output from Claude Code
- **THEN** the session buffer already contains that output when the read ends
- **AND** no drawing work is left pending for that output

#### Scenario: Quiet session after an output
- **GIVEN** a live session that has just received an output
- **WHEN** several seconds pass without new output
- **THEN** the session terminal does not cause Emacs to redraw

#### Scenario: Session that is not visible
- **GIVEN** a live session whose buffer is not shown in any window
- **WHEN** Claude Code writes an output and the batching interval passes
- **THEN** the buffer is up to date and no drawing work is left pending

#### Scenario: Output spread over several reads
- **GIVEN** a live session
- **WHEN** a long output reaches Emacs in several chunks
- **THEN** the final content of the buffer is the same as if it had arrived whole

#### Scenario: Other terminals of the user
- **GIVEN** an eat terminal opened by the user outside claude-manager
- **WHEN** there are live claude-manager sessions
- **THEN** that terminal keeps the drawing timings configured by the user

## ADDED Requirements

### Requirement: Batched output when idle
When the user has not recently interacted with a session's terminal, the system SHALL batch its output and show it at most once per interval, whether or not its buffer is visible. No output SHALL wait more than one interval. The interval SHALL be configurable, 0.2 s by default, and the user SHALL be able to disable batching. A change of the option SHALL also apply to sessions that are already open.

#### Scenario: Animated indicator
- **GIVEN** an idle session with the default interval
- **WHEN** Claude Code writes a small frame 20 times per second
- **THEN** the terminal updates about 5 times per second
- **AND** it always shows a frame no more than 0.2 s late

#### Scenario: Batching disabled
- **GIVEN** an open, idle session
- **WHEN** the user disables batching and Claude Code writes
- **THEN** the output is shown as soon as Emacs reads it, without restarting the session

### Requirement: Immediate response when interacting
After a key, a paste or a click that the user sends to a session's terminal, the system SHALL show that session's output as soon as Emacs reads it, until one second after the last input. Interacting with one session MUST NOT change the batching of the others.

#### Scenario: First key with pending output
- **GIVEN** an idle session with output that has been read but is not shown yet
- **WHEN** the user presses a key and Claude Code responds with the echo
- **THEN** when the echo is read, the pending output and the echo are shown, in that order

#### Scenario: Paste or click
- **GIVEN** an idle session
- **WHEN** the user pastes text or clicks in its terminal and Claude Code responds
- **THEN** the response is shown as soon as Emacs reads it

#### Scenario: Back to idle
- **GIVEN** a session in which the user has just typed
- **WHEN** more than one second passes without input and Claude Code keeps writing
- **THEN** the output is batched again

#### Scenario: Another idle session
- **GIVEN** two sessions with continuous output
- **WHEN** the user types in one
- **THEN** the output of the other is still batched

### Requirement: Terminal queries without waiting
When Claude Code asks the terminal for data, such as the cursor position or its capabilities, the system SHALL answer as soon as Emacs reads the query, also when idle and even if the query arrives split over two reads.

#### Scenario: Query when idle
- **GIVEN** an idle session with pending output
- **WHEN** Claude Code asks for the cursor position
- **THEN** it receives the answer without waiting for the interval
- **AND** the position takes the pending output into account

#### Scenario: Split query
- **GIVEN** an idle session
- **WHEN** a query reaches Emacs in two reads
- **THEN** it is answered when the second one is read

### Requirement: Output intact when batching
Batching the output MUST NOT lose, duplicate or reorder anything Claude Code writes, including titles and escape sequences or characters split between two reads. When the process ends, the buffer SHALL contain all its output.

#### Scenario: Same result with and without batching
- **GIVEN** an output with text, colors, cursor movements and titles, cut at arbitrary points
- **WHEN** the same output reaches an idle session and another one with batching disabled
- **THEN** the text, colors and titles received are the same in both

#### Scenario: The process ends with pending output
- **GIVEN** an idle session
- **WHEN** Claude Code writes a last message and exits immediately
- **THEN** the buffer contains that message

### Requirement: No timers after ending
When a session's process ends or its buffer is killed, by any route and with or without pending output, the system MUST NOT leave any work of its terminal scheduled.

#### Scenario: Kill the buffer with pending output
- **GIVEN** an idle session with output that has been read but is not shown yet
- **WHEN** the user kills its buffer
- **THEN** no timer of that terminal remains

#### Scenario: End the session without pending output
- **GIVEN** a session whose output has all been shown already
- **WHEN** the user kills it from the panel, or Claude Code exits on its own
- **THEN** no timer of that terminal remains
