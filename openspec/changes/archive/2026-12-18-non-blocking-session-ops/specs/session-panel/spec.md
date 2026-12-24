## MODIFIED Requirements

### Requirement: Emacs does not block
Receiving session events, updating the panel and running the user's actions on sessions (create, resume, kill) MUST NOT perceptibly block the user's interaction with Emacs, and processing each event MUST NOT delay Claude Code more than 50 ms. Waits for external processes (`claude`, `ssh`) and time limits MUST run without Emacs actively waiting.

#### Scenario: Several sessions working at once
- **GIVEN** four sessions in TRABAJANDO that generate events continuously
- **WHEN** the user edits a file in another buffer
- **THEN** editing responds without perceptible pauses

#### Scenario: Resume a session with a slow `claude`
- **GIVEN** a local MUERTA session and a `claude` that takes several seconds to answer the background sessions query
- **WHEN** the user resumes it from the panel
- **THEN** the command returns instantly and the user can keep editing in another buffer without perceptible pauses while the query lasts

### Requirement: Order by attention
The panel SHALL sort sessions by state in this order: NECESITA-PERMISO, TERMINÓ, TRABAJANDO, ESPERA, MUERTA; and, within the same state, by the oldest state change first. A session whose operation is waiting for a confirmation from the user SHALL be sorted together with those in NECESITA-PERMISO.

#### Scenario: A session asks for permission
- **GIVEN** the panel shows sessions in TRABAJANDO and ESPERA
- **WHEN** a session moves to NECESITA-PERMISO
- **THEN** that session appears first in the panel

#### Scenario: State tie
- **GIVEN** two sessions in TERMINÓ, one for 10 minutes and the other for 1 minute
- **WHEN** the user looks at the panel
- **THEN** the one from 10 minutes ago appears first

#### Scenario: An operation waits for confirmation
- **GIVEN** the panel shows sessions in TRABAJANDO and a MUERTA session that is being resumed
- **WHEN** the operation of that session starts waiting for a confirmation
- **THEN** that session appears ahead of those in TRABAJANDO

## ADDED Requirements

### Requirement: Visible operation in progress
While a session is being created, resumed or killed, its row SHALL show the operation in progress (INICIANDO, RETOMANDO, DETENIENDO or CONFIRMAR) instead of the state, without changing the state of the session. The operation MUST NOT be saved in the registry.

#### Scenario: Resuming shows the operation
- **GIVEN** a MUERTA session
- **WHEN** the user resumes it and the system is still querying whether the conversation is still active
- **THEN** the row shows RETOMANDO
- **AND** when Claude Code is launched the row moves to ESPERA

#### Scenario: Emacs is closed in the middle of an operation
- **GIVEN** a MUERTA session that is being resumed
- **WHEN** Emacs is closed before launching Claude Code and the user opens the panel again
- **THEN** the session appears MUERTA and can be resumed

### Requirement: Provisional row when creating
When a session is created, the panel SHALL instantly show a row in INICIANDO. The session MUST be saved in the registry only when Claude Code is launched. If the creation fails or is cancelled, the row SHALL disappear.

#### Scenario: Successful creation
- **WHEN** the user creates a session in a valid directory
- **THEN** a row in INICIANDO appears instantly
- **AND** when Claude Code is launched the row moves to ESPERA and the session is in the registry

#### Scenario: The creation fails
- **GIVEN** a creation in progress
- **WHEN** the creation fails
- **THEN** the error is shown, the row disappears and the registry does not contain the session

### Requirement: Paused confirmation
When an operation needs a decision from the user that is only known midway, the operation SHALL pause in CONFIRMAR and give notice in the echo area, without opening the minibuffer on its own. Resuming on that row SHALL ask the question in the minibuffer; killing on it SHALL cancel the operation. A pause without an answer SHALL expire and cancel the operation.

#### Scenario: The conversation is still in the background
- **GIVEN** a MUERTA session whose conversation is still in the background and the option to stop it when resuming at its default value
- **WHEN** the user resumes it
- **THEN** the row moves to CONFIRMAR and a message in the echo area says what is being asked and which key answers it
- **AND** the minibuffer does not open until the user presses the resume key on the row

#### Scenario: The user confirms
- **GIVEN** a row in CONFIRMAR
- **WHEN** the user presses the resume key on it and answers yes
- **THEN** the operation continues from where it paused

#### Scenario: The user declines
- **GIVEN** a row in CONFIRMAR
- **WHEN** the user presses the resume key on it and answers no
- **THEN** the operation ends with the same rejection message as before and the session is still MUERTA

#### Scenario: The pause expires
- **GIVEN** a row in CONFIRMAR
- **WHEN** the expiry time passes without an answer
- **THEN** the operation is cancelled, the row goes back to its state and nothing is launched

#### Scenario: The option decides without asking
- **GIVEN** the option to stop the active conversation when resuming set to always stop or never stop
- **WHEN** the user resumes a session whose conversation is still active
- **THEN** the operation does not pause and follows the value of the option

### Requirement: One operation per session
The system MUST NOT run two operations at once on the same session. A new request on a session with an operation in progress SHALL be rejected with a message, except the kill one, which SHALL cancel the operation and stop its processes.

#### Scenario: Resume twice
- **GIVEN** a session that is being resumed
- **WHEN** the user asks to resume it again
- **THEN** a message is shown saying that the operation is still in progress and no second process is launched

#### Scenario: Cancel an operation in progress
- **GIVEN** a session that is being resumed
- **WHEN** the user asks to kill it
- **THEN** the operation is cancelled, its helper processes end, Claude Code is not launched and the session is still MUERTA

### Requirement: Errors of asynchronous operations
An error that occurs after the command returned SHALL be shown in the echo area with the same text it had when the error was signaled synchronously, and the row SHALL show it in its tooltip until the next action on it. Errors detectable before the operation starts SHALL still be signaled instantly.

#### Scenario: The host does not respond when resuming
- **GIVEN** a MUERTA remote session whose host does not respond
- **WHEN** the user resumes it and the preflight time runs out
- **THEN** the echo area shows the message of a host that did not respond and the session is still MUERTA
- **AND** the row's tooltip shows that message

#### Scenario: Immediate error
- **WHEN** the user asks to resume a session that is not MUERTA
- **THEN** the error is signaled instantly and no operation starts
