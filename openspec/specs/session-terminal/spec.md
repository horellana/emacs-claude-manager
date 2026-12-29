# session-terminal Specification

## Purpose

Defines the Emacs terminal where each Claude Code session runs, local or remote: that Claude Code draws in exactly the space the window gives it, the buffer's own keys and how that buffer is named.

## Requirements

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
- **AND** the session does not move to WORKING

#### Scenario: RET sends the input
- **GIVEN** the buffer of a live session with text typed in the input
- **WHEN** the user presses `RET`
- **THEN** Claude Code receives the prompt and the session moves to WORKING

#### Scenario: C-g sends Esc
- **GIVEN** a live session in WORKING whose buffer is selected
- **WHEN** the user presses `C-g`
- **THEN** Claude Code receives Esc and interrupts the turn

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
The terminal of a session SHALL keep everything Claude Code has written since it was last started, without discarding old lines, as long as the buffer exists.

#### Scenario: Long conversation
- **GIVEN** a session whose output is several times the height of the window
- **WHEN** the user scrolls up to the beginning of the buffer
- **THEN** they see the first output of Claude Code since it was last started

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

### Requirement: Wheel speed
The user SHALL be able to choose how many lines Claude Code scrolls per notch of the wheel in full-screen sessions, local and remote. The default SHALL be 3. The value SHALL be applied when a session is created or resumed, without modifying the global Claude Code configuration. A value that is not a positive integer SHALL be treated as not setting any speed.

#### Scenario: Default value
- **GIVEN** a user who has not configured the wheel speed
- **WHEN** they create a session and turn the wheel one notch over a conversation longer than the window
- **THEN** the conversation scrolls 3 lines

#### Scenario: Value chosen by the user
- **GIVEN** the wheel speed configured to 5
- **WHEN** the user creates a session
- **THEN** Claude Code receives speed 5 for that session

#### Scenario: Remote session
- **GIVEN** the wheel speed configured to 5
- **WHEN** the user creates a session in `/ssh:mac:/Users/hector/proyecto`
- **THEN** the Claude Code process on `mac` receives speed 5
- **AND** the global Claude Code configuration on `mac` does not change

#### Scenario: Resume a session
- **GIVEN** a DEAD session created with speed 3
- **WHEN** the user changes the speed to 5 and resumes the session
- **THEN** Claude Code receives speed 5

#### Scenario: No speed set
- **GIVEN** the wheel speed configured to `nil`
- **WHEN** the user creates a session
- **THEN** claude-manager does not pass any speed to Claude Code
- **AND** the one the user has in their Claude Code configuration applies, if any

#### Scenario: Invalid value
- **GIVEN** the wheel speed configured to `0`, `-1`, `1.5` or `"3"`
- **WHEN** the user creates a session
- **THEN** the session is launched without claude-manager passing any speed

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
