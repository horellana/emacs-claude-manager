# Spec Delta

## MODIFIED Requirements

### Requirement: Event operation
An `event` message SHALL carry `emacs_id`, the UUID that identifies the session in Emacs, and `event`, an object with at least `hook_event_name` (one of the events the system registers) and `session_id` (a UUID). The optional event fields SHALL be texts of bounded length; fields inside `event` that the system does not know MUST be ignored. A valid event SHALL produce the same effect on the session as today and has no response.

#### Scenario: Valid event
- **GIVEN** a live session in WORKING
- **WHEN** a `Stop` event arrives through the channel with its `emacs_id` and a UUID `session_id`
- **THEN** within at most 1 second the session moves to DONE

#### Scenario: Extra field inside the event
- **WHEN** a valid event arrives whose `event` object carries a field the system does not know
- **THEN** the event is applied and the extra field is ignored

#### Scenario: Invalid conversation identifier
- **GIVEN** a live session whose Claude Code conversation is known
- **WHEN** one of its events arrives with a `session_id` that is not a UUID
- **THEN** the event is discarded and the conversation that `R` would resume does not change

#### Scenario: Event from an unknown session
- **WHEN** a valid event arrives whose `emacs_id` does not match any registered session
- **THEN** it is discarded and no session changes state

#### Scenario: Unknown event name
- **WHEN** an event arrives whose `hook_event_name` is not one of those the system registers
- **THEN** it is discarded and the session does not change state

### Requirement: Channel limits
The channel SHALL close a connection that does not complete its line within 5 seconds and SHALL accept at most 32 connections open at once, closing those that exceed the cap. Receiving a message MUST be limited to accumulating and queueing; its effect SHALL be applied in a deferred way, without blocking Emacs or the sending process.

#### Scenario: Connection that does not finish its line
- **WHEN** a process opens a connection and sends half a message without completing it
- **THEN** after 5 seconds the connection is closed and the channel keeps accepting messages

#### Scenario: Many connections at once
- **GIVEN** 32 open connections that send nothing
- **WHEN** another connection is opened
- **THEN** that connection is closed
- **AND** Emacs keeps responding to the user without perceptible pauses

#### Scenario: Burst of valid events
- **GIVEN** four sessions in WORKING that send events continuously
- **WHEN** the user edits a file in another buffer
- **THEN** editing responds without perceptible pauses and each session reflects its latest state
