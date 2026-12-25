## MODIFIED Requirements

### Requirement: Message format
Each message SHALL be a single line with a JSON object terminated by a newline, of at most 16 KiB (16384 bytes, newline included), and only one per connection. The object MUST have `v` equal to `1` and `op` equal to `event`, with exactly the fields of that operation. A message that does not follow the format MUST be discarded without changing any state. The channel MUST NOT send anything to whoever connects to it.

#### Scenario: Unknown version
- **WHEN** an otherwise valid event message arrives with `v` equal to `2`
- **THEN** it is discarded and no session changes state

#### Scenario: Unknown field in the envelope
- **WHEN** a valid event message arrives with an additional field at the same level as `op`
- **THEN** it is discarded and no session changes state

#### Scenario: Line too long
- **WHEN** a process sends more than 16 KiB without a newline
- **THEN** the connection is closed without processing anything

#### Scenario: Invalid JSON or extreme nesting
- **WHEN** a line that is not valid JSON arrives, or JSON with thousands of nesting levels
- **THEN** it is discarded and Emacs keeps running

#### Scenario: Fragmented message
- **WHEN** a valid message arrives split into several chunks within the time limit
- **THEN** it is processed as if it had arrived whole

#### Scenario: A process asks for a password
- **WHEN** a process sends a message with `op` equal to `password`, also while a remote session is being launched with one
- **THEN** the connection is closed without an answer

## REMOVED Requirements

### Requirement: Password operation
**Reason**: Emacs types the keychain password in the terminal of the session when macOS asks for it, so no process has to request it.
**Migration**: None. The only sender was the launch script, which Emacs sends with each launch.
