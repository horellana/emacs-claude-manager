# session-panel Specification

## Purpose

Lets the user see at a glance, from Emacs, the state of each Claude Code session launched from Emacs, and operate on them (create, open, rename, tag, kill and resume) from a single panel.

## Requirements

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
Before creating or resuming a session, the system SHALL check that all the external programs it needs are available, including an `nc` that supports Unix sockets. If any is missing, it MUST refuse with an error that names the missing ones, without launching Claude Code or saving anything in the registry. The system MUST NOT need `emacsclient` or the Emacs server.

#### Scenario: An external program is missing
- **GIVEN** that `jq` is not installed
- **WHEN** the user creates a session
- **THEN** the system shows an error that names `jq`
- **AND** no process is launched and no new row appears

#### Scenario: Resume without dependencies
- **GIVEN** a DEAD session and that `nc` is not installed
- **WHEN** the user resumes it
- **THEN** the system shows an error that names `nc` and the session is still DEAD

#### Scenario: Local nc without Unix socket support
- **GIVEN** a local `nc` that does not support Unix sockets
- **WHEN** the user creates a local session
- **THEN** the system shows an error that names `nc`
- **AND** Claude Code is not launched and no row is left in the panel

#### Scenario: Without emacsclient
- **GIVEN** that `emacsclient` is not installed and the Emacs server is not running
- **WHEN** the user creates a local session
- **THEN** the session is launched and its states update in the panel
- **AND** the Emacs server is still not running

### Requirement: List only sessions launched from Emacs
The panel SHALL list exactly the sessions launched from Emacs with this system, alive or dead and still registered, in a flat list without hierarchical grouping.

#### Scenario: Several sessions in different projects
- **GIVEN** three sessions launched from Emacs in two different projects
- **WHEN** the user opens the panel
- **THEN** the panel shows three rows in a single list, without sections per project

### Requirement: Observable state of each session
The system SHALL keep for each session one of these states: PERMISSION, DONE, WORKING, IDLE or DEAD, derived from the Claude Code events and from the process, and reflect it in the panel within at most 1 second of the event. A session MUST stay in PERMISSION while any permission dialog of its main conversation or of its subagents is waiting, as far as Claude Code lets it be known.

#### Scenario: The user sends a prompt
- **WHEN** the user sends a prompt to a session
- **THEN** the session moves to WORKING

#### Scenario: Claude asks for permission for a tool
- **GIVEN** a session in WORKING
- **WHEN** Claude Code asks the user for permission to continue
- **THEN** the session moves to PERMISSION

#### Scenario: The user grants the permission
- **GIVEN** a session in PERMISSION
- **WHEN** the user answers and Claude Code continues working
- **THEN** the session goes back to WORKING within at most 1 second, without waiting for the tool to finish

#### Scenario: The user rejects the permission
- **GIVEN** a session in PERMISSION
- **WHEN** the user rejects the permission request
- **THEN** the session moves to IDLE

#### Scenario: The user interrupts Claude
- **GIVEN** a session in WORKING
- **WHEN** the user interrupts the turn (Esc)
- **THEN** the session moves to IDLE

#### Scenario: The turn ends because of an error
- **GIVEN** a session in WORKING
- **WHEN** the Claude Code turn ends because of an API error
- **THEN** the session moves to DONE

#### Scenario: Claude finishes its turn
- **GIVEN** a session in WORKING
- **WHEN** Claude Code finishes responding
- **THEN** the session moves to DONE

#### Scenario: The user has already seen the result
- **GIVEN** a session in DONE
- **WHEN** the user visits the buffer of that session
- **THEN** the session moves to IDLE

#### Scenario: Claude finishes with the buffer in view
- **GIVEN** a session in WORKING whose buffer is in the selected window
- **WHEN** Claude Code finishes responding
- **THEN** the session moves directly to IDLE

#### Scenario: Claude Code announces the end of the session but the process is still alive
- **GIVEN** a live session
- **WHEN** Claude Code emits a session end (for example when clearing or resuming another conversation inside the same process) and the process keeps running
- **THEN** the session does not move to DEAD and keeps showing its states in the same row

#### Scenario: The user clears the conversation
- **GIVEN** a live session
- **WHEN** the user runs `/clear` in that session
- **THEN** the session does not move to DEAD and keeps showing its states in the same row

#### Scenario: Newly created session
- **WHEN** a session is created and has not received any prompt yet
- **THEN** the session is in IDLE

#### Scenario: The process ends
- **WHEN** the Claude Code process of a session ends for any reason
- **THEN** the session moves to DEAD

#### Scenario: Keys that do not answer the dialog
- **GIVEN** a session in PERMISSION
- **WHEN** the user moves through the options or types text without answering
- **THEN** the session stays in PERMISSION

#### Scenario: A subagent works while the main conversation waits
- **GIVEN** a session in PERMISSION because of the main conversation
- **WHEN** a subagent starts or finishes using tools
- **THEN** the session stays in PERMISSION

#### Scenario: The turn ends while a subagent waits
- **GIVEN** a session in PERMISSION because of a background subagent
- **WHEN** the turn of the main conversation ends
- **THEN** the session stays in PERMISSION

#### Scenario: Two permissions waiting
- **GIVEN** two subagents waiting for a permission each
- **WHEN** the user grants the first one and that subagent finishes its tool
- **THEN** the session stays in PERMISSION until the second one is answered

#### Scenario: The waiting subagent ends
- **GIVEN** a session in PERMISSION only because of a subagent, whose main turn already ended without anything else in the background
- **WHEN** the subagent ends without the permission having been granted
- **THEN** the session leaves PERMISSION: to WORKING if Claude Code had said that the subagent was still running, and to DONE otherwise

#### Scenario: Claude Code does not set the terminal title
- **GIVEN** a session in PERMISSION whose terminal title never changes
- **WHEN** the user grants the permission
- **THEN** the session goes back to WORKING when the tool finishes

### Requirement: Order by attention
The panel SHALL sort sessions by state in this order: PERMISSION, DONE, WORKING, IDLE, DEAD; and, within the same state, by the oldest state change first. A session whose operation is waiting for a confirmation from the user SHALL be sorted together with those in PERMISSION.

#### Scenario: A session asks for permission
- **GIVEN** the panel shows sessions in WORKING and IDLE
- **WHEN** a session moves to PERMISSION
- **THEN** that session appears first in the panel

#### Scenario: State tie
- **GIVEN** two sessions in DONE, one for 10 minutes and the other for 1 minute
- **WHEN** the user looks at the panel
- **THEN** the one from 10 minutes ago appears first

#### Scenario: An operation waits for confirmation
- **GIVEN** the panel shows sessions in WORKING and a DEAD session that is being resumed
- **WHEN** the operation of that session starts waiting for a confirmation
- **THEN** that session appears ahead of those in WORKING

### Requirement: Content of each row
Each row of the panel SHALL show the state, the name, the tags, the time elapsed since the session's last state change, the current tool, the active subagents, the context used, the worktrees of the repo and the host.

#### Scenario: Row of an active session
- **GIVEN** a local session named "Fix parser" with tag `aoc-2026` that moved to WORKING 10 seconds ago
- **WHEN** the user looks at the panel
- **THEN** its row shows the state WORKING, the name "Fix parser", the tag `aoc-2026`, a time of about 10 seconds and the host `local`

#### Scenario: Worktrees column in the header
- **WHEN** the user opens the panel
- **THEN** the header includes the `WT` column

### Requirement: Current tool
The row SHALL show the name of the last tool Claude Code started using in the current turn, while the session is in WORKING or PERMISSION. In any other state the column MUST be empty.

#### Scenario: Claude starts using a tool
- **GIVEN** a session in WORKING
- **WHEN** Claude Code starts using the `Bash` tool
- **THEN** within at most 1 second the row shows `Bash`

#### Scenario: Claude asks for permission for a tool
- **GIVEN** a session that started using the `Edit` tool
- **WHEN** Claude Code asks for permission to continue
- **THEN** the session is in PERMISSION and the row still shows `Edit`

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
- **THEN** the session moves to DEAD and the subagents column becomes empty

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

### Requirement: Session host
The row SHALL show `local` for sessions launched on the machine running Emacs and the SSH host name for remote sessions, also when the session is DEAD.

#### Scenario: Local session
- **WHEN** the user creates a session in a local directory
- **THEN** its row shows the host `local`

#### Scenario: Remote session
- **WHEN** the user creates a session in `/ssh:dev@build-box:~/proj`
- **THEN** its row shows the host `build-box`

#### Scenario: Dead remote session after restarting
- **GIVEN** a remote session on `build-box`
- **WHEN** the user restarts Emacs and opens the panel
- **THEN** the session appears DEAD with the host `build-box`

### Requirement: Automatic name with priority for the manual name
The name of a session SHALL be, in order of priority: the name the user gave it; if there is none, the title Claude Code generated for the conversation; if there is none, the name of the launch directory. The generated title SHALL be taken from the terminal title Claude Code emits, without its leading status mark, as soon as it arrives and while the session is alive, local or remote; the transcript title SHALL be used as a fallback. An empty title MUST NOT replace the previous one.

#### Scenario: New session without a title yet
- **WHEN** a session is created in `~/Projects/cv-maker`
- **THEN** its name is `cv-maker`

#### Scenario: Claude generates a title
- **GIVEN** a session without a manual name
- **WHEN** Claude Code generates a title for the conversation
- **THEN** the session name becomes that title

#### Scenario: The title arrives through the terminal before the end of the turn
- **GIVEN** a live session without a manual name, in WORKING
- **WHEN** Claude Code emits the terminal title "◑ Lentitud del CI en synapse"
- **THEN** the session name becomes "Lentitud del CI en synapse" without waiting for the turn to end

#### Scenario: Remote session
- **GIVEN** a live session without a manual name in `/ssh:mac:/Users/hector/work/synapse-platform`
- **WHEN** Claude Code emits the terminal title "✳ Lentitud del CI en synapse"
- **THEN** the session name becomes "Lentitud del CI en synapse"

#### Scenario: Only the status mark changes
- **GIVEN** a session whose name is "Lentitud del CI en synapse"
- **WHEN** Claude Code emits "◐ Lentitud del CI en synapse" and then "✳ Lentitud del CI en synapse"
- **THEN** the session name does not change and the saved registry is not written again

#### Scenario: Empty terminal title
- **GIVEN** a session whose name is "Fix parser"
- **WHEN** Claude Code emits a terminal title that is empty or made up only of the status mark
- **THEN** the session name is still "Fix parser"

#### Scenario: The user renames the session
- **WHEN** the user renames a session to "diseño-estados"
- **THEN** its name is "diseño-estados"
- **AND** it stays that way even if Claude Code generates or changes its title

#### Scenario: The user removes the manual name
- **GIVEN** a session renamed to "diseño-estados" whose generated title is "Fix parser"
- **WHEN** the user renames it with an empty text
- **THEN** its name is "Fix parser" again

#### Scenario: Title generated while there was a manual name
- **GIVEN** a live session renamed to "diseño-estados" and without a generated title
- **WHEN** Claude Code emits the terminal title "✳ Fix parser" and then the user renames it with an empty text
- **THEN** its name becomes "Fix parser"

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
- **THEN** the session appears in state DEAD with the name "diseño-estados" and tag `urgente`

#### Scenario: The automatic name survives the restart
- **GIVEN** a session without a manual name whose generated title is "Fix parser"
- **WHEN** the user restarts Emacs and opens the panel
- **THEN** the session appears DEAD with the name "Fix parser"

#### Scenario: Unreadable registry
- **GIVEN** that the registry file is corrupt or has an unknown format
- **WHEN** the user opens the panel
- **THEN** the panel opens empty and reports the problem
- **AND** the original content is kept unchanged in a separate file, which the warning names

### Requirement: Resume dead sessions
The user SHALL be able to resume a DEAD session from the panel. Resuming it relaunches Claude Code on the same conversation, in the same directory, keeping its name and tags.

#### Scenario: Resume after restarting Emacs
- **GIVEN** a DEAD session named "diseño-estados"
- **WHEN** the user resumes it from the panel
- **THEN** a terminal opens with the same Claude Code conversation
- **AND** the row is still named "diseño-estados" and moves to IDLE

### Requirement: Kill and forget sessions
The user SHALL be able to kill a live session from the panel and SHALL be able to delete a DEAD session from the registry. Both actions MUST ask for confirmation. Forgetting a session SHALL also kill its terminal buffer, if it still exists and has not been put to another use.

#### Scenario: Kill a live session
- **WHEN** the user asks to kill a live session and confirms
- **THEN** the Claude Code process ends and the session moves to DEAD

#### Scenario: Forget a dead session
- **WHEN** the user asks to delete a DEAD session and confirms
- **THEN** the session disappears from the panel and the registry

#### Scenario: Forget a dead session with a buffer
- **GIVEN** a DEAD session whose terminal buffer still exists
- **WHEN** the user asks to delete it and confirms
- **THEN** that buffer no longer exists

#### Scenario: Forget a dead session whose buffer has another use
- **GIVEN** a DEAD session in whose buffer the user started another program or another major mode
- **WHEN** the user asks to delete the session and confirms
- **THEN** the session is deleted and that buffer is not touched

#### Scenario: The user cancels
- **WHEN** the user asks to kill a session and does not confirm
- **THEN** the session stays the same

### Requirement: Single-key commands
The panel SHALL offer magit-style single-key commands: open the session buffer, create, rename, edit tags, kill, resume, refresh, move between rows and show a menu with all the available commands.

#### Scenario: Open a session
- **WHEN** the user presses the open key on the row of a live session
- **THEN** the terminal buffer of that session is shown

#### Scenario: Open a dead session with a buffer
- **GIVEN** a DEAD session whose terminal buffer still exists
- **WHEN** the user presses the open key on its row
- **THEN** that buffer is shown and the session is not resumed

#### Scenario: Open a dead session without a buffer
- **GIVEN** a DEAD session without a terminal buffer
- **WHEN** the user presses the open key on its row
- **THEN** a message says that the session is dead and which key resumes it

#### Scenario: Open a dead session whose buffer has another use
- **GIVEN** a DEAD session in whose buffer the user started another program or another major mode
- **WHEN** the user presses the open key on its row
- **THEN** the message is the same as without a buffer

#### Scenario: Help menu
- **WHEN** the user presses the help key in the panel
- **THEN** a menu is shown with all the panel commands and their keys

### Requirement: Emacs does not block
Receiving session events, updating the panel and running the user's actions on sessions (create, resume, kill) MUST NOT perceptibly block the user's interaction with Emacs, and processing each event MUST NOT delay Claude Code more than 50 ms. Waits for external processes (`claude`, `ssh`) and time limits MUST run without Emacs actively waiting.

#### Scenario: Several sessions working at once
- **GIVEN** four sessions in WORKING that generate events continuously
- **WHEN** the user edits a file in another buffer
- **THEN** editing responds without perceptible pauses

#### Scenario: Resume a session with a slow `claude`
- **GIVEN** a local DEAD session and a `claude` that takes several seconds to answer the background sessions query
- **WHEN** the user resumes it from the panel
- **THEN** the command returns instantly and the user can keep editing in another buffer without perceptible pauses while the query lasts

### Requirement: Repo worktrees
The row of a live session SHALL show how many Claude Code worktrees the git repo of its directory has and the total disk space they take, as `<n> <size>` (for example `3 1.2G`), with units of 1024. Only worktrees registered in git under `<repo>/.claude/worktrees/` that are not marked as prunable count. All the sessions of the same repo on the same host MUST show the same value.

#### Scenario: Repo with Claude Code worktrees
- **GIVEN** a session in a repo with two worktrees in `.claude/worktrees/` that take 1 GiB and 200 MiB
- **WHEN** its worktrees are computed
- **THEN** the row shows `2 1.2G`

#### Scenario: Two sessions of the same repo
- **GIVEN** two live sessions in the same repo and the same host, one in the main directory and the other inside one of its worktrees
- **WHEN** their worktrees are computed
- **THEN** both rows show the same number and the same size

#### Scenario: Same directory on different hosts
- **GIVEN** a local session and a remote one whose repo has the same path
- **WHEN** their worktrees are computed
- **THEN** each row shows the worktrees of its own host

#### Scenario: Worktrees outside .claude/worktrees
- **GIVEN** a repo with a worktree in `../feature-x` and none in `.claude/worktrees/`
- **WHEN** its worktrees are computed
- **THEN** the session's `WT` column stays empty

#### Scenario: Worktree deleted without git
- **GIVEN** a repo whose only worktree in `.claude/worktrees/` was deleted from disk without `git worktree remove`
- **WHEN** its worktrees are computed
- **THEN** that worktree does not count and the `WT` column stays empty

#### Scenario: Directory outside a git repo
- **WHEN** the worktrees of a session whose directory is not in a git repo are computed
- **THEN** the `WT` column stays empty

#### Scenario: Dead session
- **WHEN** a session moves to DEAD
- **THEN** its `WT` column becomes empty and is not computed

### Requirement: Session inside a worktree
When a session's directory is inside one of the counted worktrees of its repo, the `WT` column of that row SHALL end with `*`. The other sessions of the repo MUST NOT carry the mark.

#### Scenario: Session launched in a worktree
- **GIVEN** two sessions of the same repo, one in `.claude/worktrees/fix-a` and the other in the main directory
- **WHEN** the repo has 3 worktrees that take 1.2 GiB
- **THEN** the first one shows `3 1.2G*` and the second one `3 1.2G`

### Requirement: Worktrees recomputation
The system SHALL recompute the worktrees of a repo when one of its sessions finishes a turn, when one of its subagents ends or when the session ends, and SHALL compute it at most once every 60 seconds per repo and host. The panel's refresh command SHALL recompute the repos of all live sessions without waiting for that interval. There SHALL never be two simultaneous computations of the same repo.

#### Scenario: First computation
- **GIVEN** a newly created session without a worktrees value
- **WHEN** Claude Code finishes its first turn
- **THEN** the `WT` column shows `…` while it is computed and then the result

#### Scenario: Consecutive events
- **GIVEN** a repo whose last computation ended 10 seconds ago
- **WHEN** Claude Code finishes another turn in a session of that repo
- **THEN** the repo is not recomputed until the 60 seconds have passed, and then it is recomputed only once

#### Scenario: Event during a computation
- **GIVEN** a computation of a repo in progress
- **WHEN** a subagent of a session of that repo ends
- **THEN** no second simultaneous computation starts and the repo is left pending recomputation

#### Scenario: Manual refresh
- **GIVEN** a repo computed 5 seconds ago
- **WHEN** the user presses `g` in the panel
- **THEN** the repo is recomputed without waiting for the 60-second interval

#### Scenario: No events
- **GIVEN** a visible panel and sessions in IDLE without new events
- **WHEN** several minutes pass
- **THEN** no worktrees computation runs

### Requirement: Worktrees computation failure
The worktrees computation is best effort. If it does not end within 30 seconds it SHALL be cancelled, and if it fails or is cancelled, the row SHALL show the last known value followed by `?`, or just `?` if there is none. The repo MUST NOT be recomputed until the next event that triggers it. The panel MUST keep working in every case.

#### Scenario: Computation that exceeds the time
- **GIVEN** a repo whose row shows `2 340M` and whose size computation takes more than 30 seconds
- **WHEN** it is recomputed
- **THEN** the computation is cancelled at 30 seconds and the row shows `2 340M?`

#### Scenario: git is missing on the machine
- **GIVEN** a session on a machine without `git`
- **WHEN** its worktrees are computed
- **THEN** the `WT` column shows `?` and the rest of the panel works normally

#### Scenario: Successful computation after a failure
- **GIVEN** a repo whose row shows `2 340M?`
- **WHEN** the next computation ends well
- **THEN** the row shows the new value without `?`

#### Scenario: Long computation without blocking
- **GIVEN** a repo whose worktrees take 20 seconds to measure
- **WHEN** it is recomputed
- **THEN** the user can keep editing in another buffer without perceptible pauses

### Requirement: State color according to the attention it asks for
The state cell SHALL be shown with its own face per state: PERMISSION as an error in bold, DONE as a success in bold, WORKING without color, IDLE and DEAD dimmed, and DEAD (connection) as a warning. In PERMISSION and DONE rows the name MUST be in bold.

#### Scenario: Session that asks for permission
- **GIVEN** a session in PERMISSION
- **WHEN** the user looks at the panel
- **THEN** the state cell uses the PERMISSION face, which inherits from `error`
- **AND** the name of the row is in bold

#### Scenario: Session that finished
- **GIVEN** a session in DONE
- **WHEN** the user looks at the panel
- **THEN** the state cell uses the DONE face, which inherits from `success`
- **AND** the name of the row is in bold

#### Scenario: Session working or waiting
- **GIVEN** a session in WORKING and another in IDLE
- **WHEN** the user looks at the panel
- **THEN** the WORKING state has no color of its own and the IDLE state is dimmed
- **AND** the name of neither of them is in bold

#### Scenario: Session dead because of connection loss
- **GIVEN** a remote session DEAD because the connection was lost
- **WHEN** the user looks at the panel
- **THEN** the `DEAD (connection)` cell uses the warning face

### Requirement: Dimmed rows for dead sessions
All the cells of a DEAD session SHALL be dimmed, including the state one, except the state cell of a DEAD (connection), which keeps its warning.

#### Scenario: Dead session
- **GIVEN** a DEAD session with tags, context and a remote host
- **WHEN** the user looks at the panel
- **THEN** all the cells of its row are dimmed

#### Scenario: Session dead because of the connection
- **GIVEN** a session DEAD because of connection loss
- **WHEN** the user looks at the panel
- **THEN** the state cell is shown as a warning and the rest of the row is dimmed

### Requirement: Differentiated secondary columns
In sessions that are not dead, the secondary columns SHALL be shown as follows: Tags and Tool with their own faces; Time and `local` dimmed; a remote host with its own face; the `*` mark of WT in bold; `—`, `…` and empty cells dimmed; the `?` of WT and of Host as a warning. In PERMISSION, the tool MUST be shown as an error.

#### Scenario: Local and remote host
- **GIVEN** a local session and another on host `build`
- **WHEN** the user looks at the panel
- **THEN** `local` is dimmed and `build` uses the remote host face

#### Scenario: Tool that asks for permission
- **GIVEN** a session in PERMISSION whose current tool is `Bash`
- **WHEN** the user looks at the panel
- **THEN** the `Bash` cell uses the error face

#### Scenario: Failed worktrees computation
- **GIVEN** a session whose worktrees computation failed and shows `2 625M?`
- **WHEN** the user looks at the panel
- **THEN** the `?` mark uses the warning face and the value `2 625M` has no color of its own

#### Scenario: Session inside a worktree
- **GIVEN** a session whose WT cell is `2 625M*`
- **WHEN** the user looks at the panel
- **THEN** the `*` mark is in bold

#### Scenario: Context without data
- **GIVEN** a session without finished turns
- **WHEN** the user looks at the panel
- **THEN** the context cell `—` is dimmed

### Requirement: Context used thresholds
The context cell SHALL be shown as a warning from a low threshold and as an error from a high threshold, both configurable by the user and by default 70% and 90%. Below the low threshold it MUST have no color of its own.

#### Scenario: Low context
- **GIVEN** a session with context `45%`
- **WHEN** the user looks at the panel
- **THEN** the context cell has no color of its own

#### Scenario: Context at the low threshold
- **GIVEN** the default thresholds and a session with context `70%`
- **WHEN** the user looks at the panel
- **THEN** the context cell uses the warning face

#### Scenario: Context at the high threshold
- **GIVEN** the default thresholds and a session with context `90%`
- **WHEN** the user looks at the panel
- **THEN** the context cell uses the error face

#### Scenario: Custom thresholds
- **GIVEN** the user configured the thresholds at 50% and 80%
- **WHEN** a session has context `60%`
- **THEN** the context cell uses the warning face

### Requirement: Long wait
When a session has been in PERMISSION or DONE for at least a configurable time (5 minutes by default), the time cell SHALL be shown as a warning instead of dimmed. In the other states it MUST stay dimmed.

#### Scenario: Unattended permission
- **GIVEN** a session that moved to PERMISSION 6 minutes ago
- **WHEN** the user looks at the panel
- **THEN** the time cell uses the warning face

#### Scenario: Recent permission
- **GIVEN** a session that moved to PERMISSION 30 seconds ago
- **WHEN** the user looks at the panel
- **THEN** the time cell is dimmed

#### Scenario: Working for a long time
- **GIVEN** a session in WORKING for 20 minutes
- **WHEN** the user looks at the panel
- **THEN** the time cell is dimmed

### Requirement: Customizable colors that follow the theme
Each face of the panel SHALL belong to the customization group `claude-manager-faces` and MUST inherit from standard Emacs faces without setting colors of its own, in order to adapt to the active theme. The user MUST be able to change any of them with the native face customization tools.

#### Scenario: Faces without fixed colors
- **WHEN** any face of the `claude-manager-faces` group is inspected
- **THEN** it defines an inheritance and does not define a foreground or background color

#### Scenario: Customization by the user
- **GIVEN** the user changed the color of the PERMISSION face
- **WHEN** the panel refreshes
- **THEN** the PERMISSION cells are shown with the color chosen by the user

#### Scenario: Theme change
- **GIVEN** the panel open with a light theme
- **WHEN** the user loads a dark theme
- **THEN** the panel colors follow the standard faces of the new theme without restarting the panel

### Requirement: Color is not the only signal
Adding colors MUST NOT change the text of any cell: the state, the values and the `*` and `?` marks can still be read without color, for example in a terminal without colors.

#### Scenario: Text intact
- **GIVEN** a session in PERMISSION with context `92%`
- **WHEN** the text of its row is read without properties
- **THEN** it is identical to what the panel showed before colors were added

### Requirement: Explanatory tooltips
The state, context and worktrees cells SHALL show, on hover, a text that explains their value, such as "Context used: 62%" or "Claude worktrees: count and size on disk; the session is inside a worktree".

#### Scenario: Context tooltip
- **GIVEN** a session with context `62%`
- **WHEN** the user hovers over the cell
- **THEN** they see a text explaining that it is the percentage of context used in the last turn

#### Scenario: Worktrees tooltip with a failure
- **GIVEN** a session whose WT cell ends in `?`
- **WHEN** the user hovers over the cell
- **THEN** they see a text explaining that the last computation failed and that the value is the last known one

### Requirement: Visible operation in progress
While a session is being created, resumed or killed, its row SHALL show the operation in progress (STARTING, RESUMING, STOPPING or CONFIRM) instead of the state, without changing the state of the session. The operation MUST NOT be saved in the registry.

#### Scenario: Resuming shows the operation
- **GIVEN** a DEAD session
- **WHEN** the user resumes it and the system is still querying whether the conversation is still active
- **THEN** the row shows RESUMING
- **AND** when Claude Code is launched the row moves to IDLE

#### Scenario: Emacs is closed in the middle of an operation
- **GIVEN** a DEAD session that is being resumed
- **WHEN** Emacs is closed before launching Claude Code and the user opens the panel again
- **THEN** the session appears DEAD and can be resumed

### Requirement: Provisional row when creating
When a session is created, the panel SHALL instantly show a row in STARTING. The session MUST be saved in the registry only when Claude Code is launched. If the creation fails or is cancelled, the row SHALL disappear.

#### Scenario: Successful creation
- **WHEN** the user creates a session in a valid directory
- **THEN** a row in STARTING appears instantly
- **AND** when Claude Code is launched the row moves to IDLE and the session is in the registry

#### Scenario: The creation fails
- **GIVEN** a creation in progress
- **WHEN** the creation fails
- **THEN** the error is shown, the row disappears and the registry does not contain the session

### Requirement: Paused confirmation
When an operation needs a decision from the user that is only known midway, the operation SHALL pause in CONFIRM and give notice in the echo area, without opening the minibuffer on its own. Resuming on that row SHALL ask the question in the minibuffer; killing on it SHALL cancel the operation. A pause without an answer SHALL expire and cancel the operation.

#### Scenario: The conversation is still in the background
- **GIVEN** a DEAD session whose conversation is still in the background and the option to stop it when resuming at its default value
- **WHEN** the user resumes it
- **THEN** the row moves to CONFIRM and a message in the echo area says what is being asked and which key answers it
- **AND** the minibuffer does not open until the user presses the resume key on the row

#### Scenario: The user confirms
- **GIVEN** a row in CONFIRM
- **WHEN** the user presses the resume key on it and answers yes
- **THEN** the operation continues from where it paused

#### Scenario: The user declines
- **GIVEN** a row in CONFIRM
- **WHEN** the user presses the resume key on it and answers no
- **THEN** the operation ends with the same rejection message as before and the session is still DEAD

#### Scenario: The pause expires
- **GIVEN** a row in CONFIRM
- **WHEN** the expiry time passes without an answer
- **THEN** the operation is cancelled, the row goes back to its state and nothing is launched

#### Scenario: The option decides without asking
- **GIVEN** the option to stop the active conversation when resuming set to always stop or never stop
- **WHEN** the user resumes a session whose conversation is still active
- **THEN** the operation does not pause and follows the value of the option

### Requirement: One operation per session
The system MUST NOT run two operations at once on the same session. A new request on a session with an operation in progress SHALL be rejected with a message, except the kill one, which SHALL cancel the operation and stop its processes.

#### Scenario: Resume twice
- **GIVEN** a session that is being resumed
- **WHEN** the user asks to resume it again
- **THEN** a message is shown saying that the operation is still in progress and no second process is launched

#### Scenario: Cancel an operation in progress
- **GIVEN** a session that is being resumed
- **WHEN** the user asks to kill it
- **THEN** the operation is cancelled, its helper processes end, Claude Code is not launched and the session is still DEAD

### Requirement: Errors of asynchronous operations
An error that occurs after the command returned SHALL be shown in the echo area with the same text it had when the error was signaled synchronously, and the row SHALL show it in its tooltip until the next action on it. Errors detectable before the operation starts SHALL still be signaled instantly.

#### Scenario: The host does not respond when resuming
- **GIVEN** a DEAD remote session whose host does not respond
- **WHEN** the user resumes it and the preflight time runs out
- **THEN** the echo area shows the message of a host that did not respond and the session is still DEAD
- **AND** the row's tooltip shows that message

#### Scenario: Immediate error
- **WHEN** the user asks to resume a session that is not DEAD
- **THEN** the error is signaled instantly and no operation starts

### Requirement: Resume a session that is still in the background
If the conversation of a local DEAD session is in a Claude Code background session on this machine, the system MUST NOT launch Claude Code on it without first stopping it. According to the option `claude-manager-resume-stop-running`, it SHALL offer to stop it (`ask`), stop it without asking (`t`) or not stop it (`nil`).

#### Scenario: The conversation is in the background
- **GIVEN** a local DEAD session whose conversation is in a Claude Code background session with short id `51fa75a2`
- **WHEN** the user resumes it from the panel
- **THEN** the system asks whether to stop the background session `51fa75a2` in order to resume it here

#### Scenario: The user declines to stop it
- **GIVEN** a local DEAD session whose conversation is in a background session with short id `51fa75a2`
- **WHEN** the user resumes it and answers no
- **THEN** the system shows a message saying that the conversation is still in the background and that it is opened with `claude attach 51fa75a2`
- **AND** Claude Code is not launched, the background session keeps running and the session is still DEAD

#### Scenario: The user agrees to stop it
- **GIVEN** a local DEAD session whose conversation is in a background session
- **WHEN** the user resumes it and answers yes
- **THEN** the background session stops before Claude Code is launched
- **AND** a terminal opens with the same conversation, the row keeps its name and tags and moves to IDLE

#### Scenario: Stop it without asking
- **GIVEN** the option `claude-manager-resume-stop-running` is `t` and a local DEAD session whose conversation is in a background session
- **WHEN** the user resumes it
- **THEN** nothing is asked, the background session stops and then a terminal opens with the same conversation

#### Scenario: Never stop it
- **GIVEN** the option `claude-manager-resume-stop-running` is `nil` and a local DEAD session whose conversation is in a background session with short id `51fa75a2`
- **WHEN** the user resumes it
- **THEN** nothing is asked and the system shows the message saying that the conversation is still in the background and that it is opened with `claude attach 51fa75a2`
- **AND** Claude Code is not launched, the background session keeps running and the session is still DEAD

#### Scenario: It does not stop in time
- **GIVEN** a local DEAD session whose conversation is in a background session that does not stop within 10 seconds
- **WHEN** the user resumes it and agrees to stop it
- **THEN** the system shows a message saying that it could not stop it
- **AND** Claude Code is not launched and the session is still DEAD

#### Scenario: No background session of that conversation
- **GIVEN** a local DEAD session and no background session of its conversation, or a `claude` that does not report them
- **WHEN** the user resumes it
- **THEN** nothing is asked and the session is resumed as always

### Requirement: Resume the continuation of a local conversation
If Claude Code continued the conversation of a local DEAD session in another conversation, as `/background` does, the system SHALL treat that continuation as the session's conversation: it checks whether it is still in the background, and it is the one that is resumed. If the continuation has no turns, the previous conversation SHALL be resumed.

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
- **GIVEN** a local DEAD session whose continuation has turns and is no longer in the background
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
- **GIVEN** a local DEAD session whose conversation has turns later than its move to the background
- **WHEN** the user resumes it
- **THEN** that conversation is resumed and not the continuation

#### Scenario: The user declines to stop the continuation
- **GIVEN** a local DEAD session whose continuation is still in the background
- **WHEN** the user resumes it and answers no
- **THEN** Claude Code is not launched, the continuation keeps running and the session is still DEAD
- **AND** if they resume it again, the system asks again

#### Scenario: Unreadable transcript
- **GIVEN** a local DEAD session whose transcript does not exist or cannot be read
- **WHEN** the user resumes it
- **THEN** the saved conversation is resumed, with no error for that reason

### Requirement: Option to stop the active conversation when resuming
The user SHALL be able to choose with the customizable option `claude-manager-resume-stop-running` what happens when resuming a DEAD session whose conversation is still running: `ask` asks before stopping it, `t` stops it without asking and `nil` never stops it. The default value MUST be `ask`.

#### Scenario: Default value
- **GIVEN** that the user has not changed the option `claude-manager-resume-stop-running`
- **WHEN** they resume a DEAD session whose conversation is still in a background session
- **THEN** the system asks before stopping it

#### Scenario: Change the option with customize
- **WHEN** the user opens `customize-option` on `claude-manager-resume-stop-running`
- **THEN** they can choose between asking, stopping without asking and never stopping, inside the `claude-manager` group

### Requirement: Forks do not affect the row
The events of a background fork, such as the one `/fork` creates, MUST NOT change the state, the title or the saved conversation of the session it came from, whether local or remote. Conversation changes inside the session's terminal SHALL keep updating the row, also when Claude Code runs that conversation in the background. If it cannot be known whether an event comes from a fork, it SHALL be applied.

#### Scenario: Fork and continue in the original
- **GIVEN** a live session in IDLE whose user runs `/fork` with a message
- **WHEN** the fork works and finishes in the background
- **THEN** the row keeps its state and its title

#### Scenario: Resume after forking
- **GIVEN** a session whose user ran `/fork` and which later died without more messages
- **WHEN** the user resumes it
- **THEN** the original conversation opens and not the fork

#### Scenario: Go back from the agent view
- **GIVEN** a live session whose user opened the agent view with `←`, which moves it to the background, and went back to it in the same terminal
- **WHEN** the user sends a message and Claude Code finishes responding
- **THEN** the row goes through WORKING and ends in DONE or IDLE
- **AND** the saved conversation is the one in the terminal

#### Scenario: Move to the background with a message
- **GIVEN** a session that the user moved to the background with `/background` and a message
- **WHEN** the copy works and finishes
- **THEN** the row is still in DEAD
- **AND** when resuming it, the system finds the copy and offers to stop it if it is still in the background

#### Scenario: Clear the conversation
- **GIVEN** a live session
- **WHEN** the user runs `/clear` and sends a message
- **THEN** the saved conversation becomes the new one

#### Scenario: Unreadable background session data
- **GIVEN** a background session whose `state.json` does not exist or cannot be read
- **WHEN** Claude Code emits an event
- **THEN** the event reaches the panel

#### Scenario: Emacs opened from a fork
- **GIVEN** an Emacs whose environment has the `CLAUDE_JOB_DIR` variable of a fork
- **WHEN** the user creates a local session and Claude Code finishes responding
- **THEN** the session's events reach the panel

### Requirement: Agents from the agent view do not affect the row
The events of an agent launched from the Claude Code agent view, opened in a session's terminal, MUST NOT change the state, the title or the saved conversation of that session, whether local or remote. The session SHALL keep updating its row when the user goes back to it. If it cannot be known whether an event comes from one of those agents, it SHALL be applied.

#### Scenario: Launch an agent from the view
- **GIVEN** a live session whose user opened the agent view with `←`
- **WHEN** the user launches a new agent there, and the agent works and finishes
- **THEN** its events do not change the state of the row or its saved conversation

#### Scenario: Go back to the session after launching an agent
- **GIVEN** a session from whose agent view an agent was launched
- **WHEN** the user goes back to the session, sends a message and Claude Code finishes responding
- **THEN** the row goes through WORKING and ends in DONE or IDLE
- **AND** the saved conversation is that of the session and not that of the agent

#### Scenario: Resume after launching an agent
- **GIVEN** a session from whose agent view an agent was launched and which later died
- **WHEN** the user resumes it
- **THEN** the conversation of the session opens and not that of the agent

#### Scenario: Only one of the signals indicates an agent
- **GIVEN** a background session whose data marks it as an agent in one field but not in the other
- **WHEN** Claude Code emits an event
- **THEN** the event reaches the panel

### Requirement: Interface in English
Every text the system itself shows SHALL be in English: panel labels and headers, tooltips, questions, messages, errors, the command menu and the descriptions of its options. Text that comes from elsewhere, such as session names, tags, paths or the output of Claude Code, MUST be shown as it is, in whatever language it is written.

#### Scenario: Panel header and states
- **GIVEN** a session waiting for a permission and another one working
- **WHEN** the user opens the panel
- **THEN** the header shows the columns `State`, `Name`, `Tags`, `Time`, `Tool`, `Sub`, `Ctx`, `WT` and `Host`
- **AND** the rows show `PERMISSION` and `WORKING`

#### Scenario: Question when resuming
- **GIVEN** a local DEAD session whose conversation is in a background session with short id `51fa75a2`
- **WHEN** the user resumes it and presses the resume key on the row in CONFIRM
- **THEN** the minibuffer asks `The conversation is still in the background (51fa75a2). Stop it and resume it here?`

#### Scenario: Remote error
- **GIVEN** a remote host `mac` where `jq` is not installed
- **WHEN** the user creates a session on that host
- **THEN** the error is `Missing programs on mac: jq`

#### Scenario: Session title in another language
- **GIVEN** a session whose generated title is "Lentitud del CI en synapse"
- **WHEN** the user looks at the panel
- **THEN** the name is shown as it is, without translation

### Requirement: Attention indicator in the mode line
The system SHALL offer an indicator in the mode line, disabled by default, with the number of sessions that wait for an answer from the user (PERMISSION or CONFIRM) and the number in DONE. A count of zero MUST NOT be shown, and with both at zero the indicator MUST NOT take up any space. It SHALL be updated at the same time as the panel, without the panel having to be open.

#### Scenario: Disabled by default
- **WHEN** the user loads the package and one of their sessions asks for a permission
- **THEN** the mode line does not change

#### Scenario: A session asks for a permission
- **GIVEN** the indicator enabled, the panel closed and a session in WORKING
- **WHEN** the session moves to PERMISSION
- **THEN** within at most 1 second the mode line shows one session waiting

#### Scenario: Paused operation
- **GIVEN** the indicator enabled
- **WHEN** an operation on a session is paused in CONFIRM
- **THEN** that session is counted as waiting, whatever its state

#### Scenario: Waiting and finished sessions
- **GIVEN** the indicator enabled
- **WHEN** there are one session in PERMISSION, two in DONE and one in WORKING
- **THEN** the mode line shows one waiting and two finished, told apart

#### Scenario: Nothing pending
- **GIVEN** the indicator showing one finished session
- **WHEN** the user visits that session
- **THEN** the indicator disappears

#### Scenario: Session that ends or is removed
- **GIVEN** the indicator showing one waiting session
- **WHEN** that session ends, or its row disappears from the panel
- **THEN** the indicator disappears

### Requirement: Access to the panel from the indicator
Clicking the indicator SHALL open the panel, and its help text SHALL say in words what each number means.

#### Scenario: Click
- **GIVEN** the indicator showing one waiting session
- **WHEN** the user clicks on it with the main button
- **THEN** the panel opens

### Requirement: Disabling the indicator
Disabling the indicator SHALL remove it from the mode line at once and leave untouched whatever other packages show there.

#### Scenario: Enable and disable
- **GIVEN** a mode line where another package shows information
- **WHEN** the user enables the indicator twice and disables it once
- **THEN** the indicator is gone and the information of the other package is still there

### Requirement: Hint in an empty panel
With no sessions, the panel SHALL say so and name the keys that create a session and that open the command menu, as they are bound at that moment. The hint MUST NOT behave as a row, and MUST disappear as soon as there is a session.

#### Scenario: First time
- **GIVEN** a user without any session
- **WHEN** they open the panel
- **THEN** it says that there are no sessions and which keys create one and show the commands

#### Scenario: Keys changed by the user
- **GIVEN** a user who bound the command that creates a session to another key
- **WHEN** they open the empty panel
- **THEN** the hint names that key

#### Scenario: First session
- **GIVEN** the panel showing the hint
- **WHEN** a session is created
- **THEN** the hint is replaced by the row of the session

#### Scenario: Last session forgotten
- **GIVEN** a panel with one session
- **WHEN** the user forgets it
- **THEN** the hint is shown

#### Scenario: Row command on the hint
- **GIVEN** the panel showing the hint
- **WHEN** the user presses a key that acts on a row
- **THEN** it answers the same as on a place without a session, and nothing changes

### Requirement: Functions set by the user are kept
The system SHALL use the function the user chose for the text of the name column and for making the terminal backend, whether it was set before or after loading the package, and MUST NOT replace it when it is loaded or started.

#### Scenario: Name function set before opening the panel
- **GIVEN** a user who set their own function for the name column in their configuration
- **WHEN** they open the panel for the first time
- **THEN** the name column shows what that function returns

#### Scenario: Backend function set before loading the terminal
- **GIVEN** a user who set their own backend function before the default terminal was loaded
- **WHEN** the default terminal is loaded
- **THEN** new sessions are still made by the user's function

#### Scenario: Nothing set
- **WHEN** a user without any of these settings opens the panel and creates a session
- **THEN** the name column shows the manual name, the title or the directory name, and the session runs in the default terminal

### Requirement: An open dialog is never hidden by other tools
While the terminal title of a session says that a dialog is open, the start or the end of other tools, of the same conversation or of a subagent, MUST NOT take the session out of PERMISSION.

#### Scenario: Another tool of the same conversation ends
- **GIVEN** a session in PERMISSION, whose title says that a dialog is open, and a second tool of the same conversation running
- **WHEN** the second tool ends, also after Claude Code sent its reminder
- **THEN** the session stays in PERMISSION

#### Scenario: Another tool of the same conversation starts
- **GIVEN** a session in PERMISSION whose title says that a dialog is open
- **WHEN** the same conversation starts another tool, or one fails
- **THEN** the session stays in PERMISSION

#### Scenario: The dialog is answered
- **GIVEN** the session of the previous scenarios
- **WHEN** the user answers and the title says that Claude Code is working
- **THEN** the session goes back to WORKING within at most 1 second

### Requirement: Forms of MCP servers
When an MCP server asks the user to fill in a form or to open an address, the session SHALL move to PERMISSION, and SHALL leave it when the user answers or closes the request.

#### Scenario: Form opened
- **GIVEN** a session in WORKING
- **WHEN** an MCP server opens a form
- **THEN** the session moves to PERMISSION within at most 1 second

#### Scenario: Form answered or closed
- **GIVEN** a session in PERMISSION because of a form
- **WHEN** the user accepts it, declines it or closes it
- **THEN** the session goes back to WORKING

#### Scenario: Form of a background subagent
- **GIVEN** a form opened by a subagent while the main conversation was still working
- **WHEN** the turn of the main conversation ends
- **THEN** the session stays in PERMISSION until the form is answered or closed

#### Scenario: Only the reminder arrives
- **GIVEN** a session in WORKING
- **WHEN** Claude Code only reminds that a form or an address request is waiting
- **THEN** the session moves to PERMISSION

#### Scenario: The answer is left to the user
- **WHEN** Claude Code runs the hook of a form
- **THEN** the hook answers nothing and Claude Code shows the form

### Requirement: Turn that ends with subagents still running
When a turn ends and Claude Code reports subagents or workflows still running, the session SHALL be in WORKING, since Claude Code goes on by itself when they end, and MUST NOT count as finished in the indicator. The row SHALL update the title and the context used as at the end of any turn.

#### Scenario: Subagent still running
- **GIVEN** a session in WORKING
- **WHEN** its turn ends with a subagent still running
- **THEN** the session stays in WORKING, also if the user is looking at it
- **AND** the context column shows the percentage of that turn

#### Scenario: Claude Code finishes afterwards
- **GIVEN** the session of the previous scenario
- **WHEN** the subagent ends, Claude Code goes on and its turn ends with nothing running
- **THEN** the session moves to DONE, without having gone through DONE before

#### Scenario: Claude Code does not go on
- **GIVEN** a session in WORKING whose subagents ended
- **WHEN** Claude Code reports that it has been idle
- **THEN** the session moves to DONE, or to IDLE if the user is looking at it

### Requirement: Turn that ends with commands still running
When a turn ends and Claude Code reports other tasks still running, such as commands, the session SHALL move to DONE or IDLE as at the end of any turn, and the state cell SHALL also show how many there are, with an explanation in its tooltip. The mark MUST NOT change the order, the color or what the indicator counts.

#### Scenario: Command still running
- **GIVEN** a session in WORKING that the user is not looking at
- **WHEN** its turn ends with one command still running
- **THEN** the row shows `DONE +1`
- **AND** its tooltip says that a background task is still running

#### Scenario: The user looks at the session
- **GIVEN** a row with `DONE +1`
- **WHEN** the user visits the session
- **THEN** the row shows `IDLE +1`

#### Scenario: The command ends
- **GIVEN** a row with `DONE +1`
- **WHEN** the command ends, Claude Code goes on and its turn ends with nothing running
- **THEN** the row shows `WORKING` and then `DONE`

#### Scenario: Claude Code does not report it
- **GIVEN** a Claude Code version that does not say what is still running, or says it in a way that is not understood
- **WHEN** a turn ends
- **THEN** the session moves to DONE or IDLE as always

#### Scenario: Subagent and command at once
- **WHEN** a turn ends with a subagent and a command still running
- **THEN** the row shows `WORKING`, without a number

### Requirement: Go to the next session that needs the user
The system SHALL offer a command, usable from any buffer and with a key in the panel, that shows the next session waiting for an answer or finished without having been looked at, in the order of the panel. Repeating it SHALL go through all of them before returning to one already visited. The system MUST NOT set a global key for it.

#### Scenario: From another buffer
- **GIVEN** a session in PERMISSION, another in DONE and a user editing a file
- **WHEN** the user runs the command
- **THEN** the terminal of the session in PERMISSION is shown in the selected window

#### Scenario: Go through all of them
- **GIVEN** a session in PERMISSION that the user does not answer and two in DONE
- **WHEN** the user runs the command four times
- **THEN** it shows the one in PERMISSION, each of the two in DONE, and again the one in PERMISSION

#### Scenario: A session asks again
- **GIVEN** a session in PERMISSION already visited, which was answered and asks for another permission, and another in PERMISSION already visited and not answered
- **WHEN** the user runs the command from another buffer
- **THEN** the one that asks again is shown

#### Scenario: Paused operation
- **GIVEN** a session in CONFIRM and no other that needs the user
- **WHEN** the user runs the command
- **THEN** the panel is shown with the cursor on its row

#### Scenario: Nothing pending
- **GIVEN** no session that needs the user
- **WHEN** the user runs the command
- **THEN** a message says so and the window does not change

#### Scenario: Only the current one
- **GIVEN** a user in the terminal of the only session that needs them
- **WHEN** they run the command
- **THEN** a message says that no other session needs them and the window does not change

#### Scenario: From the panel
- **WHEN** the user presses the key of the command in the panel
- **THEN** the next session is shown, whatever the row of the cursor, and the menu of commands lists that key

### Requirement: Checking nc does not block Emacs
Checking that the local `nc` supports Unix sockets SHALL be done in the background with an explicit time limit, as part of the operation shown in the row. The result for an `nc` already checked SHALL be reused while its file does not change.

#### Scenario: Local nc that does not answer
- **GIVEN** a local `nc` not checked before that hangs
- **WHEN** the user creates a local session
- **THEN** Emacs keeps responding and the row shows STARTING
- **AND** when the time limit runs out an error that names `nc` is shown, the row disappears and the `nc` process ends

#### Scenario: Cancel during the check
- **GIVEN** a local session being created whose `nc` is still being checked
- **WHEN** the user asks to kill it
- **THEN** the row disappears, the `nc` process ends and Claude Code is not launched

#### Scenario: Unusable nc when resuming a conversation in the background
- **GIVEN** a DEAD local session whose conversation is in the background and an `nc` without Unix socket support
- **WHEN** the user resumes it
- **THEN** the system shows an error that names `nc` and the session is still DEAD
- **AND** the background session is not stopped
