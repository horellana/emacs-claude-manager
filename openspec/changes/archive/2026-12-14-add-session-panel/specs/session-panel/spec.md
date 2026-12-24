# Spec Delta

## Purpose

Lets the user see at a glance, from Emacs, the state of each Claude Code session launched from Emacs, and operate on them (create, open, rename, tag, kill and resume) from a single panel.

## ADDED Requirements

### Requirement: Launch transparent sessions from Emacs
The system SHALL launch each session by running the official, unmodified `claude` CLI in a terminal inside Emacs, using the authentication the user already has configured (including the subscription). The system MUST NOT modify the user's global Claude Code configuration.

#### Scenario: Create a session from the panel
- **WHEN** the user creates a session from the panel by choosing a directory
- **THEN** a terminal buffer opens with Claude Code running in that directory
- **AND** the session appears in the panel

#### Scenario: The global configuration stays intact
- **GIVEN** the user's global Claude Code configuration file
- **WHEN** the user creates, uses and kills sessions from Emacs
- **THEN** that file does not change

#### Scenario: Sessions outside Emacs are not affected
- **WHEN** the user runs `claude` in a terminal outside Emacs while there are sessions in the panel
- **THEN** that session does not appear in the panel
- **AND** that session does not send events to Emacs

### Requirement: Dependencies checked before launching
Before creating or resuming a session, the system SHALL check that all the external programs it needs are available. If any is missing, it MUST refuse with an error that names the missing ones, without launching Claude Code or registering anything.

#### Scenario: An external program is missing
- **GIVEN** that `jq` is not installed
- **WHEN** the user creates a session
- **THEN** the system shows an error that names `jq`
- **AND** no process is launched and no new row appears

#### Scenario: Resume without dependencies
- **GIVEN** a MUERTA session and that `emacsclient` is not installed
- **WHEN** the user resumes it
- **THEN** the system shows an error that names `emacsclient` and the session stays MUERTA

### Requirement: List only sessions launched from Emacs
The panel SHALL list exactly the sessions launched from Emacs with this system, alive or dead and still registered, in a flat list without hierarchical grouping.

#### Scenario: Several sessions in different projects
- **GIVEN** three sessions launched from Emacs in two different projects
- **WHEN** the user opens the panel
- **THEN** the panel shows three rows in a single list, without sections per project

### Requirement: Observable state of each session
The system SHALL keep for each session one of these states: NECESITA-PERMISO, TERMINÓ, TRABAJANDO, ESPERA or MUERTA, derived from the Claude Code events and from the process, and reflect it in the panel within at most 1 second of the event.

#### Scenario: The user sends a prompt
- **WHEN** the user sends a prompt to a session
- **THEN** the session moves to TRABAJANDO

#### Scenario: Claude asks for permission for a tool
- **GIVEN** a session in TRABAJANDO
- **WHEN** Claude Code asks the user for permission to continue
- **THEN** the session moves to NECESITA-PERMISO

#### Scenario: The user grants the permission
- **GIVEN** a session in NECESITA-PERMISO
- **WHEN** the user answers and Claude Code continues working
- **THEN** the session goes back to TRABAJANDO

#### Scenario: The user rejects the permission
- **GIVEN** a session in NECESITA-PERMISO
- **WHEN** the user rejects the permission request
- **THEN** the session moves to ESPERA

#### Scenario: The user interrupts Claude
- **GIVEN** a session in TRABAJANDO
- **WHEN** the user interrupts the turn (Esc)
- **THEN** the session moves to ESPERA

#### Scenario: The turn ends because of an error
- **GIVEN** a session in TRABAJANDO
- **WHEN** the Claude Code turn ends because of an API error
- **THEN** the session moves to TERMINÓ

#### Scenario: Claude finishes its turn
- **GIVEN** a session in TRABAJANDO
- **WHEN** Claude Code finishes responding
- **THEN** the session moves to TERMINÓ

#### Scenario: The user has already seen the result
- **GIVEN** a session in TERMINÓ
- **WHEN** the user visits the buffer of that session
- **THEN** the session moves to ESPERA

#### Scenario: Claude finishes with the buffer in view
- **GIVEN** a session in TRABAJANDO whose buffer is in the selected window
- **WHEN** Claude Code finishes responding
- **THEN** the session moves directly to ESPERA

#### Scenario: Claude Code announces the end of the session but the process is still alive
- **GIVEN** a live session
- **WHEN** Claude Code emits a session end (for example when clearing or resuming another conversation inside the same process) and the process keeps running
- **THEN** the session does not move to MUERTA and keeps showing its states in the same row

#### Scenario: The user clears the conversation
- **GIVEN** a live session
- **WHEN** the user runs `/clear` in that session
- **THEN** the session does not move to MUERTA and keeps showing its states in the same row

#### Scenario: Newly created session
- **WHEN** a session is created and has not received any prompt yet
- **THEN** the session is in ESPERA

#### Scenario: The process ends
- **WHEN** the Claude Code process of a session ends for any reason
- **THEN** the session moves to MUERTA

### Requirement: Order by attention
The panel SHALL sort sessions by state in this order: NECESITA-PERMISO, TERMINÓ, TRABAJANDO, ESPERA, MUERTA; and, within the same state, by the oldest state change first.

#### Scenario: A session asks for permission
- **GIVEN** the panel shows sessions in TRABAJANDO and ESPERA
- **WHEN** a session moves to NECESITA-PERMISO
- **THEN** that session appears first in the panel

#### Scenario: State tie
- **GIVEN** two sessions in TERMINÓ, one for 10 minutes and the other for 1 minute
- **WHEN** the user looks at the panel
- **THEN** the one from 10 minutes ago appears first

### Requirement: Content of each row
Each row of the panel SHALL show the state, the name, the tags and the time elapsed since the session's last state change.

#### Scenario: Row of an active session
- **GIVEN** a session named "Fix parser" with tag `aoc-2026` that moved to TRABAJANDO 10 seconds ago
- **WHEN** the user looks at the panel
- **THEN** its row shows the state TRABAJANDO, the name "Fix parser", the tag `aoc-2026` and a time of about 10 seconds

### Requirement: Automatic name with priority for the manual name
The name of a session SHALL be, in order of priority: the name the user gave it; if there is none, the title Claude Code generated for the conversation; if there is none, the name of the launch directory.

#### Scenario: New session without a title yet
- **WHEN** a session is created in `~/Projects/cv-maker`
- **THEN** its name is `cv-maker`

#### Scenario: Claude generates a title
- **GIVEN** a session without a manual name
- **WHEN** Claude Code generates a title for the conversation
- **THEN** the session name becomes that title

#### Scenario: The user renames the session
- **WHEN** the user renames a session to "diseño-estados"
- **THEN** its name is "diseño-estados"
- **AND** it stays that way even if Claude Code generates or changes its title

#### Scenario: The user removes the manual name
- **GIVEN** a session renamed to "diseño-estados" whose generated title is "Fix parser"
- **WHEN** the user renames it with an empty text
- **THEN** its name is "Fix parser" again

#### Scenario: The automatic title is not available
- **GIVEN** a session without a manual name
- **WHEN** the Claude Code title cannot be obtained
- **THEN** the session keeps the name of the directory and the panel keeps working

### Requirement: Editable automatic tags
When creating a session, the system SHALL assign it as tags the name of the root of the project that contains the launch directory and, if the launch directory is different from that root, also the name of the launch directory. The user SHALL be able to replace the tags of a session.

#### Scenario: Launched in the project root
- **WHEN** a session is created in `~/Projects/emacs-claude-manager`
- **THEN** its tags are `emacs-claude-manager`

#### Scenario: Launched in a subfolder
- **WHEN** a session is created in `~/Projects/emacs-claude-manager/lisp`
- **THEN** its tags are `emacs-claude-manager` and `lisp`

#### Scenario: Launched outside a project
- **WHEN** a session is created in a directory that does not belong to any project
- **THEN** its only tag is the name of that directory

#### Scenario: The user edits the tags
- **WHEN** the user changes the tags of a session to `guix` and `urgente`
- **THEN** the row shows exactly `guix` and `urgente`

### Requirement: Persistence across Emacs restarts
The system SHALL preserve, across Emacs restarts, the record of each session with its identifier, that of its conversation, directory, manual name, last generated title and tags.

#### Scenario: Restart Emacs
- **GIVEN** a session renamed to "diseño-estados" with tag `urgente`
- **WHEN** the user closes and reopens Emacs and opens the panel
- **THEN** the session appears in state MUERTA with the name "diseño-estados" and tag `urgente`

#### Scenario: The automatic name survives the restart
- **GIVEN** a session without a manual name whose generated title is "Fix parser"
- **WHEN** the user restarts Emacs and opens the panel
- **THEN** the session appears MUERTA with the name "Fix parser"

#### Scenario: Unreadable registry
- **GIVEN** that the registry file is corrupt or has an unknown format
- **WHEN** the user opens the panel
- **THEN** the panel opens empty and reports the problem
- **AND** the original content is kept unchanged in a separate file, which the warning names

### Requirement: Resume dead sessions
The user SHALL be able to resume a MUERTA session from the panel. Resuming it relaunches Claude Code on the same conversation, in the same directory, keeping its name and tags.

#### Scenario: Resume after restarting Emacs
- **GIVEN** a MUERTA session named "diseño-estados"
- **WHEN** the user resumes it from the panel
- **THEN** a terminal opens with the same Claude Code conversation
- **AND** the row is still named "diseño-estados" and moves to ESPERA

### Requirement: Kill and forget sessions
The user SHALL be able to kill a live session from the panel and SHALL be able to delete a MUERTA session from the registry. Both actions MUST ask for confirmation.

#### Scenario: Kill a live session
- **WHEN** the user asks to kill a live session and confirms
- **THEN** the Claude Code process ends and the session moves to MUERTA

#### Scenario: Forget a dead session
- **WHEN** the user asks to delete a MUERTA session and confirms
- **THEN** the session disappears from the panel and the registry

#### Scenario: The user cancels
- **WHEN** the user asks to kill a session and does not confirm
- **THEN** the session stays the same

### Requirement: Single-key commands
The panel SHALL offer magit-style single-key commands: open the session buffer, create, rename, edit tags, kill, resume, refresh, move between rows and show a menu with all the available commands.

#### Scenario: Open a session
- **WHEN** the user presses the open key on the row of a live session
- **THEN** the terminal buffer of that session is shown

#### Scenario: Help menu
- **WHEN** the user presses the help key in the panel
- **THEN** a menu is shown with all the panel commands and their keys

### Requirement: Emacs does not block
Receiving session events and updating the panel MUST NOT perceptibly block the user's interaction with Emacs, and processing each event MUST NOT delay Claude Code more than 50 ms.

#### Scenario: Several sessions working at once
- **GIVEN** four sessions in TRABAJANDO that generate events continuously
- **WHEN** the user edits a file in another buffer
- **THEN** editing responds without perceptible pauses
