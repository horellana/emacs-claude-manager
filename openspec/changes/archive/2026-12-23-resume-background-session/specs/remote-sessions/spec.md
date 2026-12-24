# Spec Delta

## MODIFIED Requirements

### Requirement: Resume a remote session
The user SHALL be able to resume a MUERTA remote session, which relaunches Claude Code on the same host and directory on the same conversation. If a Claude Code process of that same conversation is still alive on the remote host, the system MUST NOT launch a second process without first ending that one. According to the option `claude-manager-resume-stop-running`, it SHALL offer the user to end it and resume (`ask`, the default), end it without asking (`t`) or never end it (`nil`).

#### Scenario: Resume after a drop
- **GIVEN** a remote session MUERTA because of connection loss, with no live Claude Code process on the remote
- **WHEN** the user resumes it
- **THEN** a terminal opens with the same conversation on the same host and directory
- **AND** the row keeps its name and tags and moves to ESPERA

#### Scenario: The conversation is still alive on the remote
- **GIVEN** a MUERTA remote session whose Claude Code process is still running on the remote host
- **WHEN** the user resumes it
- **THEN** the system asks whether to end the remote process of that conversation in order to resume it

#### Scenario: The user declines to end the remote process
- **GIVEN** a MUERTA remote session whose Claude Code process is still running on the remote host
- **WHEN** the user resumes it and answers no to the question
- **THEN** the system shows a message saying that the conversation is still active on the host
- **AND** no second process is launched, the remote process stays alive and the session is still MUERTA

#### Scenario: The user agrees to end the remote process
- **GIVEN** a MUERTA remote session whose Claude Code process is still running on the remote host
- **WHEN** the user resumes it and answers yes to the question
- **THEN** the previous remote process of that conversation ends before the new one is launched

#### Scenario: The remote process does not end
- **GIVEN** the user agreed to end the remote process of a conversation
- **WHEN** that process is still alive after the termination time limit
- **THEN** the system shows an error saying so, does not launch a second process and the session is still MUERTA

#### Scenario: End the remote process without asking
- **GIVEN** the option `claude-manager-resume-stop-running` is `t` and a MUERTA remote session whose Claude Code process is still running on the remote host
- **WHEN** the user resumes it
- **THEN** nothing is asked, the previous remote process ends and then the new one is launched

#### Scenario: Never end the remote process
- **GIVEN** the option `claude-manager-resume-stop-running` is `nil` and a MUERTA remote session whose Claude Code process is still running on the remote host
- **WHEN** the user resumes it
- **THEN** nothing is asked and the system shows a message saying that the conversation is still active on the host
- **AND** no second process is launched, the remote process stays alive and the session is still MUERTA

## ADDED Requirements

### Requirement: Resume a remote session that is still in the background
If, on the remote host, the conversation of a MUERTA session is in a Claude Code background session, the system MUST NOT launch Claude Code on it without first stopping it. According to the option `claude-manager-resume-stop-running`, it SHALL offer to stop it (`ask`), stop it without asking (`t`) or not stop it (`nil`). The check does not open additional ssh connections when there is no background session.

#### Scenario: The conversation is in the background on the remote
- **GIVEN** a MUERTA remote session whose conversation is in a Claude Code background session with short id `51fa75a2` on the host
- **WHEN** the user resumes it
- **THEN** the system asks whether to stop the background session `51fa75a2` in order to resume it here

#### Scenario: The user declines to stop the background session
- **GIVEN** a MUERTA remote session whose conversation is in a background session with short id `51fa75a2` on the host
- **WHEN** the user resumes it and answers no
- **THEN** the system shows a message saying that the conversation is still in the background on the host and that it is opened with `claude attach 51fa75a2`
- **AND** Claude Code is not launched, the background session keeps running and the session is still MUERTA

#### Scenario: The user agrees to stop the background session
- **GIVEN** a MUERTA remote session whose conversation is in a background session on the host
- **WHEN** the user resumes it and answers yes
- **THEN** the background session stops before Claude Code is launched
- **AND** a terminal opens with the same conversation and the session moves to ESPERA

#### Scenario: Stop the remote background session without asking
- **GIVEN** the option `claude-manager-resume-stop-running` is `t` and a MUERTA remote session whose conversation is in a background session on the host
- **WHEN** the user resumes it
- **THEN** nothing is asked, the background session stops and then a terminal opens with the same conversation

#### Scenario: Never stop the remote background session
- **GIVEN** the option `claude-manager-resume-stop-running` is `nil` and a MUERTA remote session whose conversation is in a background session with short id `51fa75a2` on the host
- **WHEN** the user resumes it
- **THEN** nothing is asked and the system shows the message saying that the conversation is still in the background on the host and that it is opened with `claude attach 51fa75a2`
- **AND** Claude Code is not launched, the background session keeps running and the session is still MUERTA

#### Scenario: The background session does not stop
- **GIVEN** a MUERTA remote session whose conversation is in a background session that does not stop within 10 seconds
- **WHEN** the user resumes it and agrees to stop it
- **THEN** the system shows a message saying that it could not stop it
- **AND** Claude Code is not launched and the session is still MUERTA

#### Scenario: Another conversation in the background
- **GIVEN** a MUERTA remote session and, on the host, background sessions only of other conversations
- **WHEN** the user resumes it
- **THEN** nothing is asked and the session is resumed as always

#### Scenario: Claude Code does not report background sessions
- **GIVEN** a host whose Claude Code does not support `claude agents --json` or whose response cannot be read
- **WHEN** the user resumes a MUERTA remote session
- **THEN** the session is resumed as before this change, with no error for that reason

### Requirement: Resume the continuation of a remote conversation
If Claude Code continued the conversation of a MUERTA remote session in another conversation, as `/background` does, the system SHALL treat that continuation as the session's conversation: it checks whether it is still in the background, and it is the one that is resumed. If the continuation has no turns, the previous conversation SHALL be resumed. The check MUST NOT open additional ssh connections.

#### Scenario: The continuation is still in the background
- **GIVEN** a remote session that the user moved to the background with `/background`, whose continuation is still running on the host with short id `e39f6161`
- **WHEN** the user resumes it
- **THEN** the system asks whether to stop the background session `e39f6161` in order to resume it here

#### Scenario: Resume with what was done in the background
- **GIVEN** a remote session moved to the background with `/background`, whose continuation had at least one turn
- **WHEN** the user resumes it and agrees to stop the background session
- **THEN** a terminal opens with the whole conversation, including what was done in the background
- **AND** the row keeps its name and tags, and later resumes start from that conversation

#### Scenario: The continuation already ended
- **GIVEN** a MUERTA remote session whose continuation has turns and is no longer in the background
- **WHEN** the user resumes it
- **THEN** nothing is asked and a terminal opens with the continuation

#### Scenario: The continuation has no turns
- **GIVEN** a remote session moved to the background with `/background`, with no turns in the continuation
- **WHEN** the user resumes it and agrees to stop the background session
- **THEN** the background session stops and a terminal opens with the previous conversation

#### Scenario: First turn while the question is open
- **GIVEN** the question to stop a continuation that had no turns when the resume began
- **WHEN** the continuation completes its first turn and then the user answers yes
- **THEN** a terminal opens with the continuation, including that turn

#### Scenario: The user continued in the previous conversation
- **GIVEN** a MUERTA remote session whose conversation has turns later than its move to the background
- **WHEN** the user resumes it
- **THEN** that conversation is resumed and not the continuation

#### Scenario: The user declines to stop the continuation
- **GIVEN** a MUERTA remote session whose continuation is still in the background on the host
- **WHEN** the user resumes it and answers no
- **THEN** Claude Code is not launched, the continuation keeps running and the session is still MUERTA
- **AND** if they resume it again, the system asks again

#### Scenario: Unreadable transcript
- **GIVEN** a MUERTA remote session whose transcript does not exist or cannot be read
- **WHEN** the user resumes it
- **THEN** the saved conversation is resumed, with no error for that reason

#### Scenario: A single question for the same background session
- **GIVEN** a MUERTA remote session whose only live conversation on the host is a background session that runs as `claude --session-id ID`
- **WHEN** the user resumes it and agrees to stop it
- **THEN** no additional question is asked about an active process of the conversation
