# Spec Delta

## ADDED Requirements

### Requirement: Window size in an event
An event MAY carry `context_window_size`, the context window of the model in tokens. It SHALL be accepted only as a positive integer of a plausible size; any other value MUST be ignored without discarding the event.

#### Scenario: Window size
- **WHEN** a valid event of the main conversation arrives with `context_window_size` equal to `1000000`
- **THEN** the event is applied and the session keeps that size

#### Scenario: Invalid window size
- **WHEN** a valid `Stop` event arrives whose `context_window_size` is a text, zero, negative, not an integer or absurdly large
- **THEN** the session moves to DONE and keeps the size it had
