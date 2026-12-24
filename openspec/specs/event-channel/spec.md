# event-channel Specification

## Purpose

Private channel through which sessions launched from Emacs, local or remote, send their hook events and request data from Emacs, without letting anyone who can connect to it execute code in Emacs.

## Requirements

### Requirement: The channel never executes what it receives
Emacs SHALL receive session events through its own channel, which only interprets data messages of this system's protocol. Content received through the channel MUST NOT be evaluated as code or produce any effect other than those defined for its operations. The system MUST NOT expose the Emacs server to the sessions.

#### Scenario: A message with Lisp code
- **GIVEN** an open event channel
- **WHEN** a process sends `(kill-emacs)` or another Lisp form through it, alone or inside a text field of a valid message
- **THEN** Emacs keeps running and evaluates nothing
- **AND** the connection is closed

#### Scenario: A session does not receive the address of the Emacs server
- **WHEN** the user creates or resumes a session, local or remote
- **THEN** neither the configuration nor the arguments of that session contain the address of the Emacs server
- **AND** its events reach the panel even if the Emacs server is not running

### Requirement: Message format
Each request SHALL be a single line with a JSON object terminated by a newline, of at most 16 KiB (16384 bytes, newline included), and only one per connection. The object MUST have `v` equal to `1` and `op` equal to `event` or `password`, with exactly the fields of that operation. A message that does not follow the format MUST be discarded without a response and without changing any state.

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

### Requirement: Password operation
A `password` message SHALL carry `nonce`, 8 hexadecimal characters. If the nonce is registered and has not been used, Emacs SHALL respond with one JSON line carrying the associated password in `password` (or `null` if there is none) and forget it. An unknown, expired or already used nonce SHALL be answered with `password` set to `null`. The password MUST NOT be delivered more than once.

#### Scenario: First request for a nonce
- **GIVEN** a remote launch that registered a nonce with a password
- **WHEN** the host requests the password with that nonce
- **THEN** it receives the password once

#### Scenario: Second request for the same nonce
- **GIVEN** a nonce whose password was already delivered
- **WHEN** any process requests it again with that nonce
- **THEN** the response carries `password` set to `null`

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

### Requirement: Private local socket
The local channel SHALL be a Unix socket in a private directory of the user, specific to each Emacs instance, opened when the first session is launched or resumed and closed when Emacs exits. The directory MUST have 0700 permissions and belong to the user, and the socket 0600; if the directory does not comply, the system MUST refuse to launch with an error that names it.

#### Scenario: Another user on the local machine
- **GIVEN** an open event channel
- **WHEN** another user on the machine tries to connect to it
- **THEN** the operating system denies access

#### Scenario: Directory owned by someone else
- **GIVEN** that the channel directory exists and belongs to another user or has permissions more open than 0700
- **WHEN** the user creates a session
- **THEN** the system shows an error that names that directory and launches nothing

#### Scenario: Two Emacs instances
- **GIVEN** two Emacs of the same user, each with live sessions
- **WHEN** the sessions of both generate events
- **THEN** each event reaches only the Emacs that launched its session

#### Scenario: Leftovers of an Emacs that ended badly
- **GIVEN** a socket abandoned in the channel directory by an Emacs that no longer exists
- **WHEN** the user creates a session in another Emacs
- **THEN** the abandoned socket is deleted and the session launches normally

#### Scenario: Exiting Emacs
- **GIVEN** an open event channel
- **WHEN** the user exits Emacs
- **THEN** the channel socket disappears

### Requirement: Cleanup of abandoned sockets in any language
The system SHALL delete the abandoned sockets of the channel directory whatever the language of the operating system's messages. It MUST keep any socket whose connection was not refused.

#### Scenario: System messages in Spanish
- **GIVEN** an Emacs whose system messages are in Spanish
- **AND** a socket abandoned in the channel directory by an Emacs that no longer exists
- **WHEN** the user creates the first session
- **THEN** the abandoned socket is deleted and the session launches normally

#### Scenario: Live socket with system messages in Spanish
- **GIVEN** an Emacs whose system messages are in Spanish
- **AND** the socket of another live Emacs in the channel directory
- **WHEN** the user creates the first session
- **THEN** the socket of the other Emacs is kept

### Requirement: Transcript path of an event
The system SHALL only use the transcript path of an event if it is absolute, has a single line and ends in `.jsonl`. Otherwise it MUST ignore the path and apply the rest of the event. A path that is not a text, or exceeds the length limit, still makes the event invalid.

#### Scenario: Valid path
- **GIVEN** a live session
- **WHEN** a `Stop` event arrives with the absolute path of its `.jsonl` transcript
- **THEN** the session moves to DONE
- **AND** its title and context usage are updated from that transcript

#### Scenario: Relative path
- **GIVEN** a live session
- **WHEN** a `Stop` event arrives with the path `notes.jsonl`
- **THEN** the session moves to DONE
- **AND** no file is read

#### Scenario: Path of another kind of file
- **GIVEN** a live session
- **WHEN** a `Stop` event arrives with the path `/etc/passwd`
- **THEN** the session moves to DONE
- **AND** no file is read

### Requirement: Reading a transcript does not block Emacs
When reading a local transcript, the system SHALL open only regular files, following symbolic links, and MUST take the path literally, without remote access or any other special file name handling. If it cannot read the transcript, the session MUST keep the title and the context usage it had.

#### Scenario: The path is a FIFO
- **GIVEN** a live local session with a known title
- **WHEN** a `Stop` event arrives whose path is a FIFO ending in `.jsonl`
- **THEN** Emacs keeps responding
- **AND** the session keeps its title

#### Scenario: The path looks like a remote file
- **GIVEN** a live local session
- **WHEN** a `Stop` event arrives with the path `/ssh:host:/tmp/t.jsonl`
- **THEN** Emacs opens no connection
- **AND** the session keeps its title

#### Scenario: Symbolic link to a transcript
- **GIVEN** a live local session whose transcript path is a symbolic link to a regular file
- **WHEN** its `Stop` event arrives
- **THEN** its title is updated from that transcript

### Requirement: Window size in an event
An event MAY carry `context_window_size`, the context window of the model in tokens. It SHALL be accepted only as a positive integer of a plausible size; any other value MUST be ignored without discarding the event.

#### Scenario: Window size
- **WHEN** a valid event of the main conversation arrives with `context_window_size` equal to `1000000`
- **THEN** the event is applied and the session keeps that size

#### Scenario: Invalid window size
- **WHEN** a valid `Stop` event arrives whose `context_window_size` is a text, zero, negative, not an integer or absurdly large
- **THEN** the session moves to DONE and keeps the size it had
