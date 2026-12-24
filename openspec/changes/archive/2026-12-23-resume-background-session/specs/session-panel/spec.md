# Spec Delta

## ADDED Requirements

### Requirement: Resume a session that is still in the background
If the conversation of a local MUERTA session is in a Claude Code background session on this machine, the system MUST NOT launch Claude Code on it without first stopping it. According to the option `claude-manager-resume-stop-running`, it SHALL offer to stop it (`ask`), stop it without asking (`t`) or not stop it (`nil`).

#### Scenario: The conversation is in the background
- **GIVEN** a local MUERTA session whose conversation is in a Claude Code background session with short id `51fa75a2`
- **WHEN** the user resumes it from the panel
- **THEN** the system asks whether to stop the background session `51fa75a2` in order to resume it here

#### Scenario: The user declines to stop it
- **GIVEN** a local MUERTA session whose conversation is in a background session with short id `51fa75a2`
- **WHEN** the user resumes it and answers no
- **THEN** the system shows a message saying that the conversation is still in the background and that it is opened with `claude attach 51fa75a2`
- **AND** Claude Code is not launched, the background session keeps running and the session is still MUERTA

#### Scenario: The user agrees to stop it
- **GIVEN** a local MUERTA session whose conversation is in a background session
- **WHEN** the user resumes it and answers yes
- **THEN** the background session stops before Claude Code is launched
- **AND** a terminal opens with the same conversation, the row keeps its name and tags and moves to ESPERA

#### Scenario: Stop it without asking
- **GIVEN** the option `claude-manager-resume-stop-running` is `t` and a local MUERTA session whose conversation is in a background session
- **WHEN** the user resumes it
- **THEN** nothing is asked, the background session stops and then a terminal opens with the same conversation

#### Scenario: Never stop it
- **GIVEN** the option `claude-manager-resume-stop-running` is `nil` and a local MUERTA session whose conversation is in a background session with short id `51fa75a2`
- **WHEN** the user resumes it
- **THEN** nothing is asked and the system shows the message saying that the conversation is still in the background and that it is opened with `claude attach 51fa75a2`
- **AND** Claude Code is not launched, the background session keeps running and the session is still MUERTA

#### Scenario: It does not stop in time
- **GIVEN** a local MUERTA session whose conversation is in a background session that does not stop within 10 seconds
- **WHEN** the user resumes it and agrees to stop it
- **THEN** the system shows a message saying that it could not stop it
- **AND** Claude Code is not launched and the session is still MUERTA

#### Scenario: No background session of that conversation
- **GIVEN** a local MUERTA session and no background session of its conversation, or a `claude` that does not report them
- **WHEN** the user resumes it
- **THEN** nothing is asked and the session is resumed as always

### Requirement: Resume the continuation of a local conversation
If Claude Code continued the conversation of a local MUERTA session in another conversation, as `/background` does, the system SHALL treat that continuation as the session's conversation: it checks whether it is still in the background, and it is the one that is resumed. If the continuation has no turns, the previous conversation SHALL be resumed.

#### Scenario: The continuation is still in the background
- **GIVEN** a local session that the user moved to the background with `/background`, whose continuation is still running with short id `e39f6161`
- **WHEN** the user resumes it
- **THEN** the system asks whether to stop the background session `e39f6161` in order to resume it here

#### Scenario: Resume with what was done in the background
- **GIVEN** a local session moved to the background with `/background`, whose continuation had at least one turn
- **WHEN** the user resumes it and agrees to stop the background session
- **THEN** a terminal opens with the whole conversation, including what was done in the background
- **AND** the row keeps its name and tags, and later resumes start from that conversation

#### Scenario: The continuation already ended
- **GIVEN** a local MUERTA session whose continuation has turns and is no longer in the background
- **WHEN** the user resumes it
- **THEN** nothing is asked and a terminal opens with the continuation

#### Scenario: The continuation has no turns
- **GIVEN** a local session moved to the background with `/background`, with no turns in the continuation
- **WHEN** the user resumes it and agrees to stop the background session
- **THEN** the background session stops and a terminal opens with the previous conversation

#### Scenario: First turn while the question is open
- **GIVEN** the question to stop a continuation that had no turns when the resume began
- **WHEN** the continuation completes its first turn and then the user answers yes
- **THEN** a terminal opens with the continuation, including that turn

#### Scenario: The user continued in the previous conversation
- **GIVEN** a local MUERTA session whose conversation has turns later than its move to the background
- **WHEN** the user resumes it
- **THEN** that conversation is resumed and not the continuation

#### Scenario: The user declines to stop the continuation
- **GIVEN** a local MUERTA session whose continuation is still in the background
- **WHEN** the user resumes it and answers no
- **THEN** Claude Code is not launched, the continuation keeps running and the session is still MUERTA
- **AND** if they resume it again, the system asks again

#### Scenario: Unreadable transcript
- **GIVEN** a local MUERTA session whose transcript does not exist or cannot be read
- **WHEN** the user resumes it
- **THEN** the saved conversation is resumed, with no error for that reason

### Requirement: Option to stop the active conversation when resuming
The user SHALL be able to choose with the customizable option `claude-manager-resume-stop-running` what happens when resuming a MUERTA session whose conversation is still running: `ask` asks before stopping it, `t` stops it without asking and `nil` never stops it. The default value MUST be `ask`.

#### Scenario: Default value
- **GIVEN** that the user has not changed the option `claude-manager-resume-stop-running`
- **WHEN** they resume a MUERTA session whose conversation is still in a background session
- **THEN** the system asks before stopping it

#### Scenario: Change the option with customize
- **WHEN** the user opens `customize-option` on `claude-manager-resume-stop-running`
- **THEN** they can choose between asking, stopping without asking and never stopping, inside the `claude-manager` group
