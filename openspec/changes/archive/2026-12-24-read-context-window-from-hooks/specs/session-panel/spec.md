# Spec Delta

## MODIFIED Requirements

### Requirement: Context used
When Claude Code finishes a turn, the row SHALL show what percentage of the model's context window that turn took, rounded to an integer. The window SHALL be the one Claude Code last reported for the main conversation of the session; if it reported none, the one configured for the model. The value is obtained as best effort: if it cannot be obtained, the row MUST show the last known value or, if there is none, `—`. The panel MUST keep working in every case.

#### Scenario: Claude finishes a turn
- **GIVEN** a session whose model has a window of 200,000 tokens, according to Claude Code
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

#### Scenario: Model with a window of one million
- **GIVEN** a session on a model without `[1m]` in its name, for which Claude Code reports a window of 1,000,000 tokens
- **WHEN** Claude Code finishes a turn that took 50,000 tokens of context
- **THEN** the row shows `5%`

#### Scenario: The reported window contradicts the configured one
- **GIVEN** a model configured with a window of 200,000 tokens, for which Claude Code reports 1,000,000
- **WHEN** Claude Code finishes a turn that took 50,000 tokens of context
- **THEN** the row shows `5%`

#### Scenario: Claude Code does not report the window
- **GIVEN** a Claude Code version that does not report the window, and the default configuration
- **WHEN** a turn that took 50,000 tokens finishes
- **THEN** the row shows `5%` on a current model and `25%` on a model with a window of 200,000 tokens, such as Haiku 4.5

#### Scenario: Subagent on another model
- **GIVEN** a session with a window of 1,000,000 tokens and a subagent on a model of 200,000
- **WHEN** the subagent uses tools or ends, and then Claude Code finishes a turn that took 50,000 tokens
- **THEN** the row shows `5%`
