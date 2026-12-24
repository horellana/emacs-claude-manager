# Spec Delta

## MODIFIED Requirements

### Requirement: Content of each row
Each row of the panel SHALL show the state, the name, the tags, the time elapsed since the session's last state change, the current tool, the active subagents, the context used and the host.

#### Scenario: Row of an active session
- **GIVEN** a local session named "Fix parser" with tag `aoc-2026` that moved to TRABAJANDO 10 seconds ago
- **WHEN** the user looks at the panel
- **THEN** its row shows the state TRABAJANDO, the name "Fix parser", the tag `aoc-2026`, a time of about 10 seconds and the host `local`

## ADDED Requirements

### Requirement: Current tool
The row SHALL show the name of the last tool Claude Code started using in the current turn, while the session is in TRABAJANDO or NECESITA-PERMISO. In any other state the column MUST be empty.

#### Scenario: Claude starts using a tool
- **GIVEN** a session in TRABAJANDO
- **WHEN** Claude Code starts using the `Bash` tool
- **THEN** within at most 1 second the row shows `Bash`

#### Scenario: Claude asks for permission for a tool
- **GIVEN** a session that started using the `Edit` tool
- **WHEN** Claude Code asks for permission to continue
- **THEN** the session is in NECESITA-PERMISO and the row still shows `Edit`

#### Scenario: It switches tools
- **GIVEN** a session whose row shows `Read`
- **WHEN** Claude Code starts using the `Grep` tool
- **THEN** the row shows `Grep`

#### Scenario: The turn ends
- **GIVEN** a session whose row shows `Bash`
- **WHEN** Claude Code finishes its turn, the user interrupts it or the process ends
- **THEN** the tool column becomes empty

#### Scenario: Turn without tools
- **WHEN** the user sends a prompt and Claude Code responds without using tools
- **THEN** the tool column stays empty during the whole turn

### Requirement: Active subagents
The row SHALL show how many subagents of the session have started and not ended yet. With zero active subagents the column MUST be empty. The count MUST go back to zero when the session's process ends, and it can never be negative.

#### Scenario: Claude launches two subagents
- **GIVEN** a session without active subagents
- **WHEN** Claude Code launches two subagents
- **THEN** the row shows 2

#### Scenario: A subagent ends
- **GIVEN** a session with 2 active subagents
- **WHEN** one of them ends
- **THEN** the row shows 1

#### Scenario: Subagents that continue after the end of the turn
- **GIVEN** a session with 1 active subagent in the background
- **WHEN** Claude Code finishes its turn and the subagent keeps running
- **THEN** the row still shows 1

#### Scenario: End of a subagent whose start was not seen
- **GIVEN** a session without active subagents
- **WHEN** the end of a subagent arrives whose start was not recorded
- **THEN** the column stays empty

#### Scenario: The process ends with active subagents
- **GIVEN** a session with 1 active subagent
- **WHEN** the Claude Code process ends
- **THEN** the session moves to MUERTA and the subagents column becomes empty

### Requirement: Context used
When Claude Code finishes a turn, the row SHALL show what percentage of the model's context window that turn took, rounded to an integer. The value is obtained as best effort: if it cannot be obtained, the row MUST show the last known value or, if there is none, `—`. The panel MUST keep working in every case.

#### Scenario: Claude finishes a turn
- **GIVEN** a session whose model has a window of 200,000 tokens
- **WHEN** Claude Code finishes a turn that took 50,000 tokens of context
- **THEN** the row shows `25%`

#### Scenario: Session renamed by hand
- **GIVEN** a session with a manual name
- **WHEN** Claude Code finishes a turn
- **THEN** the context column updates the same as in a session without a manual name

#### Scenario: Large entries after the response
- **GIVEN** a session, local or remote, whose transcript has more than 64 KiB of attachments written after the assistant's last response
- **WHEN** Claude Code finishes the turn
- **THEN** the context column shows the percentage of that response

#### Scenario: Session without finished turns
- **WHEN** a session is created and has not finished any turn yet
- **THEN** the context column shows `—`

#### Scenario: The data cannot be read
- **GIVEN** a session whose row shows `40%`
- **WHEN** Claude Code finishes a turn and the context usage cannot be obtained
- **THEN** the row still shows `40%`

#### Scenario: Remote session
- **GIVEN** a remote session
- **WHEN** Claude Code finishes a turn
- **THEN** the context column updates without blocking Emacs

#### Scenario: After restarting Emacs
- **WHEN** the user restarts Emacs and opens the panel
- **THEN** the context column of each session shows `—`

### Requirement: Session host
The row SHALL show `local` for sessions launched on the machine running Emacs and the SSH host name for remote sessions, also when the session is MUERTA.

#### Scenario: Local session
- **WHEN** the user creates a session in a local directory
- **THEN** its row shows the host `local`

#### Scenario: Remote session
- **WHEN** the user creates a session in `/ssh:dev@build-box:~/proj`
- **THEN** its row shows the host `build-box`

#### Scenario: Dead remote session after restarting
- **GIVEN** a remote session on `build-box`
- **WHEN** the user restarts Emacs and opens the panel
- **THEN** the session appears MUERTA with the host `build-box`
