# Spec Delta

## ADDED Requirements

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
