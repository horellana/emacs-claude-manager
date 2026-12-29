# Spec Delta

## ADDED Requirements

### Requirement: One terminal buffer per session
Resuming a session SHALL use the terminal buffer of its previous run if it still exists and has not been put to another use, and SHALL create one otherwise. A session MUST NOT have more than one terminal buffer.

#### Scenario: Resume several times
- **GIVEN** a session whose Claude Code process has ended on its own
- **WHEN** the user resumes it, the process ends again and the user resumes it again
- **THEN** there is a single terminal buffer for that session
- **AND** its name has no suffix added by resuming

#### Scenario: The dead buffer is visible
- **GIVEN** a DEAD session whose buffer is shown in one or more windows
- **WHEN** the user resumes it
- **THEN** those same windows show the resumed session, at the cursor of the terminal
- **AND** the Claude Code process sees the size of the terminal

#### Scenario: The dead buffer is hidden
- **GIVEN** a DEAD session whose buffer was shown in a window that now shows another one
- **WHEN** the user resumes it and then shows its buffer again in that window
- **THEN** the window shows the cursor of the terminal, not the beginning of the buffer

#### Scenario: The dead buffer is in another tab
- **GIVEN** a DEAD session whose buffer is shown in a tab of Emacs that is not the current one
- **WHEN** the user resumes it and then goes back to that tab
- **THEN** the window shows the cursor of the terminal, not the beginning of the buffer

#### Scenario: The user killed the dead buffer
- **GIVEN** a DEAD session whose buffer the user killed
- **WHEN** the user resumes it
- **THEN** the session opens in a new buffer

#### Scenario: The user renamed the dead buffer
- **GIVEN** a DEAD session whose buffer the user renamed
- **WHEN** the user resumes it
- **THEN** that buffer is reused and is named after the session again

#### Scenario: The buffer has another use
- **GIVEN** a DEAD session in whose buffer the user started another program or another major mode
- **WHEN** the user resumes it
- **THEN** the session opens in a new buffer and the other one is not touched

### Requirement: Content of the previous run when resuming
Resuming a session SHALL erase the content of its previous run just before starting Claude Code. Until then the buffer MUST NOT change, and a resume that ends before trying to start Claude Code MUST NOT erase or kill it.

#### Scenario: Conversation not repeated
- **GIVEN** a DEAD session whose buffer shows its conversation
- **WHEN** the user resumes it and Claude Code draws the conversation
- **THEN** the buffer contains only what the new run has written
- **AND** undoing in that buffer does not bring the previous content back

#### Scenario: The resume waits for an answer
- **GIVEN** a DEAD session whose resume is paused in CONFIRM
- **WHEN** the user looks at its buffer
- **THEN** it still has all the content of the previous run

#### Scenario: The resume does not reach the start
- **GIVEN** a DEAD session with its buffer
- **WHEN** its resume fails, is declined or is cancelled before starting Claude Code
- **THEN** the buffer keeps its content

#### Scenario: The process cannot be started
- **GIVEN** a DEAD session with its buffer
- **WHEN** Emacs fails to start the process while resuming it
- **THEN** the error is reported and the buffer still exists
- **AND** the next resume uses that same buffer

### Requirement: Runs do not affect each other
Nothing of an earlier run of a session, such as pending work, answers waiting to be typed or the end of its process, SHALL affect the terminal or the process of its current run.

#### Scenario: Late end of the previous process
- **GIVEN** a session that has just been resumed in the same buffer
- **WHEN** Emacs finishes handling the end of the previous process
- **THEN** the new process is still alive and the session is not marked DEAD

#### Scenario: No accumulation
- **GIVEN** a session resumed several times in the same buffer
- **WHEN** the user kills its buffer
- **THEN** only the cleanup of the current run is executed and no timer of that terminal remains

## MODIFIED Requirements

### Requirement: Complete terminal history
The terminal of a session SHALL keep everything Claude Code has written since it was last started, without discarding old lines, as long as the buffer exists.

#### Scenario: Long conversation
- **GIVEN** a session whose output is several times the height of the window
- **WHEN** the user scrolls up to the beginning of the buffer
- **THEN** they see the first output of Claude Code since it was last started
