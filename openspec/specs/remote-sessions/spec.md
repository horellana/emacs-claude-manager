# remote-sessions Specification

## Purpose

Lets the user launch and manage, from the panel of the local Emacs, Claude Code sessions that run on another host reachable over SSH, with the same behavior of states, order and persistence as a local session.

## Requirements

### Requirement: Launch a session on a remote host
When the user creates a session in a TRAMP directory `/ssh:<host>:<path>`, the system SHALL run the unmodified `claude` CLI on that host, in that path and with the user's authentication there, showing it in a terminal of the local Emacs. The remote host MUST NOT need Emacs or `emacsclient`.

#### Scenario: Create a remote session
- **GIVEN** a host `mac` reachable over SSH with the required remote programs
- **WHEN** the user creates a session in `/ssh:mac:/Users/hector/proyecto`
- **THEN** a terminal buffer opens in the local Emacs with Claude Code running in `/Users/hector/proyecto` on host `mac`
- **AND** the session appears in the panel in IDLE, next to the local sessions and sorted with them

#### Scenario: Remote without Emacs
- **GIVEN** a remote host without Emacs or `emacsclient` installed, with the other required programs
- **WHEN** the user creates a session there
- **THEN** the session is launched and its states update in the panel

#### Scenario: Path with special characters
- **WHEN** the user creates a remote session in a directory whose name contains spaces, single quotes and `$`
- **THEN** Claude Code runs in exactly that directory of the remote host

#### Scenario: Unsupported TRAMP method
- **WHEN** the user creates a session in a TRAMP directory whose method is not `ssh` or that uses several hops
- **THEN** the system shows an error saying that this kind of remote path is not supported
- **AND** no process is launched and no new row appears

### Requirement: Preflight check on the remote host
Before creating or resuming a remote session, the system SHALL check on the remote host, with a time limit, that the host responds, that the directory exists and that the required remote programs are available. If something fails, it MUST refuse with an error that names the host and what is missing, without launching Claude Code or registering anything.

#### Scenario: A program is missing on the remote
- **GIVEN** a remote host where `jq` is not installed
- **WHEN** the user creates a session on that host
- **THEN** the system shows an error that names the host and `jq`
- **AND** no process is launched and no new row appears

#### Scenario: nc without Unix socket support
- **GIVEN** a remote host whose `nc` does not support Unix sockets
- **WHEN** the user creates a session on that host
- **THEN** the system shows an error that names `nc`

#### Scenario: Programs outside the non-interactive PATH
- **GIVEN** a remote host where `claude` is only in the PATH of the user's login shell
- **WHEN** the user creates a session on that host
- **THEN** the check finds `claude` and the session is launched

#### Scenario: Unreachable host
- **GIVEN** a remote host that does not respond
- **WHEN** the user creates a session on that host
- **THEN** within at most 10 seconds the system shows an error that names the host
- **AND** no process is launched and no new row appears

#### Scenario: Nonexistent remote directory
- **WHEN** the user creates a session in a remote directory that does not exist
- **THEN** the system shows an error that names that directory and registers nothing

#### Scenario: Resume without remote dependencies
- **GIVEN** a DEAD remote session whose host no longer has `nc`
- **WHEN** the user resumes it
- **THEN** the system shows an error that names `nc` and the session is still DEAD

### Requirement: Claude Code authentication on the remote
Before creating or resuming a remote session, the system SHALL check that Claude Code is logged in on the remote host. If the host needs a password to unlock the user's credentials (the macOS keychain), the system SHALL ask for it in the minibuffer with hidden input. The password MUST NOT appear in the arguments of any process, MUST NOT be written to disk and MUST NOT be shown in the terminal buffer. It may only be remembered in memory, with an expiry.

#### Scenario: Keychain already unlocked
- **GIVEN** a macOS host with the user's graphical session open and Claude Code logged in
- **WHEN** the user creates a session on that host
- **THEN** the session is launched without asking for any password

#### Scenario: Keychain locked
- **GIVEN** a macOS host whose keychain is locked
- **WHEN** the user creates a session on that host
- **THEN** the system asks for the host's password in the minibuffer without showing it
- **AND** with the correct password, the session is launched with Claude Code authenticated

#### Scenario: Wrong password
- **GIVEN** a macOS host whose keychain is locked
- **WHEN** the user types a wrong password
- **THEN** the system shows an error that names the host
- **AND** no process is launched, no new row appears and that password is not remembered

#### Scenario: Remembered password
- **GIVEN** the user typed a host's password correctly less than the expiry time ago
- **WHEN** they create or resume another session on that host with the keychain locked
- **THEN** the session is launched without asking for it again

#### Scenario: Claude Code not logged in on the remote
- **GIVEN** a host where Claude Code is not logged in and there is no keychain to unlock
- **WHEN** the user creates a session on that host
- **THEN** the system shows an error saying that Claude Code is not logged in on that host
- **AND** no process is launched and no new row appears

### Requirement: Remote session events
The hook events of a remote session SHALL reach the local Emacs and produce the same states and times as in a local session. The return channel MUST be accessible only to the user on the remote host and MUST exist only while the session lasts. What the channel exposes on the host MUST be the system's own event channel, never the Emacs server.

#### Scenario: Claude finishes its turn on the remote
- **GIVEN** a remote session in WORKING
- **WHEN** Claude Code finishes responding on the remote host
- **THEN** within at most 1 second the session moves to DONE in the local panel

#### Scenario: Claude asks for permission on the remote
- **GIVEN** a remote session in WORKING
- **WHEN** Claude Code asks for permission for a tool
- **THEN** the session moves to PERMISSION and appears first in the panel

#### Scenario: Another user on the remote
- **GIVEN** a live remote session
- **WHEN** another user of the remote host tries to connect to that session's event channel
- **THEN** the remote operating system denies access

#### Scenario: Two sessions on the same host
- **GIVEN** two live remote sessions on the same host and the same directory
- **WHEN** each one generates events
- **THEN** each event changes only the state of its own session

#### Scenario: Channel from a previous run
- **GIVEN** a remote session whose previous connection dropped, leaving remains of its channel on the remote
- **WHEN** the user resumes it
- **THEN** the session is launched and its events reach the panel

#### Scenario: A process on the host tries to execute code in Emacs
- **GIVEN** a live remote session
- **WHEN** a process of the same user on the host sends Lisp or a `server.el` protocol message through the forwarded channel
- **THEN** the local Emacs evaluates nothing and the connection is closed

### Requirement: Claude Code configuration intact on the remote
The system MUST NOT modify the user's global Claude Code configuration on the remote host, and MUST NOT install files on the remote beyond those needed by the event channel of live sessions.

#### Scenario: The remote global configuration stays intact
- **GIVEN** the user's global Claude Code configuration file on the remote host
- **WHEN** the user creates, uses, kills and resumes remote sessions
- **THEN** that file does not change

#### Scenario: Remote sessions launched outside Emacs
- **WHEN** the user runs `claude` on the remote host outside Emacs while there are remote sessions in the panel
- **THEN** that session does not appear in the panel and does not send events to Emacs

### Requirement: Name and tags of a remote session
A remote session SHALL follow the same name priority as a local one, reading the generated title from the transcript on the remote host as best effort. Its automatic tags SHALL be computed on the remote, taking as project root the root of the git repository that contains the directory.

#### Scenario: Title generated on the remote
- **GIVEN** a remote session without a manual name
- **WHEN** Claude Code generates a title for the conversation on the remote host
- **THEN** the session name becomes that title

#### Scenario: Remote title not available
- **GIVEN** a remote session without a manual name
- **WHEN** the remote transcript cannot be read or the host stops responding
- **THEN** the session keeps the name of the directory and the panel keeps working

#### Scenario: Tags in a subfolder of a remote repository
- **WHEN** a session is created in `/ssh:mac:/Users/hector/proyecto/lisp`, inside the git repository `/Users/hector/proyecto`
- **THEN** its tags are `proyecto` and `lisp`

#### Scenario: Remote directory outside a repository
- **WHEN** a session is created in a remote directory that does not belong to any git repository
- **THEN** its only tag is the name of that directory

### Requirement: Connection loss
If a remote session ends because the SSH connection was lost, the session SHALL move to DEAD and its row SHALL indicate that the connection was the cause, distinguishable from a normal exit of Claude Code.

#### Scenario: The network goes down
- **GIVEN** a live remote session
- **WHEN** the connection to the remote host is lost
- **THEN** within at most 60 seconds the session moves to DEAD
- **AND** its row indicates that the connection was lost

#### Scenario: Claude ends normally
- **GIVEN** a live remote session
- **WHEN** the user exits Claude Code with `/exit`
- **THEN** the session moves to DEAD without indicating connection loss

#### Scenario: Kill a remote session
- **WHEN** the user kills a live remote session from the panel and confirms
- **THEN** the Claude Code process on the remote host ends and the session moves to DEAD
- **AND** within at most 15 seconds no process of that session nor its event channel remains on the remote host

### Requirement: Resume a remote session
The user SHALL be able to resume a DEAD remote session, which relaunches Claude Code on the same host and directory on the same conversation. If a Claude Code process of that same conversation is still alive on the remote host, the system MUST NOT launch a second process without first ending that one. According to the option `claude-manager-resume-stop-running`, it SHALL offer the user to end it and resume (`ask`, the default), end it without asking (`t`) or never end it (`nil`).

#### Scenario: Resume after a drop
- **GIVEN** a remote session DEAD because of connection loss, with no live Claude Code process on the remote
- **WHEN** the user resumes it
- **THEN** a terminal opens with the same conversation on the same host and directory
- **AND** the row keeps its name and tags and moves to IDLE

#### Scenario: The conversation is still alive on the remote
- **GIVEN** a DEAD remote session whose Claude Code process is still running on the remote host
- **WHEN** the user resumes it
- **THEN** the system asks whether to end the remote process of that conversation in order to resume it

#### Scenario: The user declines to end the remote process
- **GIVEN** a DEAD remote session whose Claude Code process is still running on the remote host
- **WHEN** the user resumes it and answers no to the question
- **THEN** the system shows a message saying that the conversation is still active on the host
- **AND** no second process is launched, the remote process stays alive and the session is still DEAD

#### Scenario: The user agrees to end the remote process
- **GIVEN** a DEAD remote session whose Claude Code process is still running on the remote host
- **WHEN** the user resumes it and answers yes to the question
- **THEN** the previous remote process of that conversation ends before the new one is launched

#### Scenario: The remote process does not end
- **GIVEN** the user agreed to end the remote process of a conversation
- **WHEN** that process is still alive after the termination time limit
- **THEN** the system shows an error saying so, does not launch a second process and the session is still DEAD

#### Scenario: End the remote process without asking
- **GIVEN** the option `claude-manager-resume-stop-running` is `t` and a DEAD remote session whose Claude Code process is still running on the remote host
- **WHEN** the user resumes it
- **THEN** nothing is asked, the previous remote process ends and then the new one is launched

#### Scenario: Never end the remote process
- **GIVEN** the option `claude-manager-resume-stop-running` is `nil` and a DEAD remote session whose Claude Code process is still running on the remote host
- **WHEN** the user resumes it
- **THEN** nothing is asked and the system shows a message saying that the conversation is still active on the host
- **AND** no second process is launched, the remote process stays alive and the session is still DEAD

### Requirement: Persistence of remote sessions
The registry SHALL preserve across Emacs restarts that a session is remote, with its host and directory, without changing the version of the registry format.

#### Scenario: Restart Emacs with a remote session
- **GIVEN** a remote session in `/ssh:mac:/Users/hector/proyecto` renamed to "api"
- **WHEN** the user restarts Emacs and opens the panel
- **THEN** the session appears DEAD with the name "api"
- **AND** when resumed it is relaunched on host `mac`

#### Scenario: Open the panel without a connection
- **GIVEN** a registry with remote sessions and the remote host powered off
- **WHEN** the user opens the panel
- **THEN** the panel opens without waiting for the host and shows those sessions as DEAD

### Requirement: Emacs does not block with remote sessions
Receiving events from remote sessions, reading their title, computing their worktrees, redrawing the panel, creating, resuming and killing remote sessions, and unlocking the keychain MUST NOT do synchronous I/O with the remote host. Every call to the host MUST have an explicit time limit and, when it runs out or is cancelled, MUST end its local processes.

#### Scenario: Slow host while reading the title
- **GIVEN** a remote session whose host takes several seconds to respond
- **WHEN** Claude Code finishes a turn and its title is read
- **THEN** the user can keep editing in another buffer without perceptible pauses

#### Scenario: Slow host while computing worktrees
- **GIVEN** a remote session whose host takes several seconds to respond
- **WHEN** the worktrees of its repo are computed
- **THEN** the user can keep editing in another buffer without perceptible pauses

#### Scenario: Slow host when resuming
- **GIVEN** a DEAD remote session whose host takes several seconds to respond to the preflight
- **WHEN** the user resumes it
- **THEN** the command returns instantly and the user can keep editing in another buffer without perceptible pauses until the session is launched or fails

#### Scenario: Slow host when creating
- **GIVEN** a host that takes several seconds to respond
- **WHEN** the user creates a session on that host
- **THEN** the command returns instantly and the user can keep editing in another buffer without perceptible pauses

#### Scenario: Wait for a session that was just killed to end
- **GIVEN** a remote session that the user has just killed and whose process is still alive on the host
- **WHEN** the user resumes it within the grace period
- **THEN** the system rechecks the host with timers until the process ends or the period runs out, without blocking Emacs

#### Scenario: Cancel a remote operation
- **GIVEN** a remote operation in progress with a live ssh
- **WHEN** the user cancels it
- **THEN** the ssh and its local child processes end

### Requirement: Worktrees of remote sessions
The worktrees of a remote session SHALL be computed on its remote host, over SSH and without opening a TRAMP connection, with the same rules as those of a local session. The result MUST be the same on hosts with GNU tools and on BSD or macOS hosts.

#### Scenario: Session on a macOS host
- **GIVEN** a remote session on a macOS host whose repo has two worktrees in `.claude/worktrees/`
- **WHEN** its worktrees are computed
- **THEN** the row shows `2` followed by the total size, without opening a TRAMP connection

#### Scenario: Unreachable host
- **GIVEN** a remote session whose row shows `1 80M` and whose host stops responding
- **WHEN** its worktrees are recomputed
- **THEN** the row shows `1 80M?` within at most 30 seconds

### Requirement: Keychain password requested when answering
When a remote operation finds that the host's keychain is locked and there is no remembered password, the operation SHALL pause in CONFIRM. The password SHALL be requested in the minibuffer with hidden input only when the user answers on that row, and its verification MUST NOT block Emacs.

#### Scenario: Keychain locked when resuming
- **GIVEN** a DEAD remote session on a macOS host with the keychain locked and no remembered password
- **WHEN** the user resumes it
- **THEN** the row moves to CONFIRM without opening the minibuffer
- **AND** pressing the resume key on the row asks for the password with hidden input and, if it is correct, the session is launched

#### Scenario: Remembered password
- **GIVEN** a remembered and still valid password for the host
- **WHEN** the user creates or resumes a session on that host with the keychain locked
- **THEN** the operation does not pause and the session is launched without asking for it again

### Requirement: Resume a remote session that is still in the background
If, on the remote host, the conversation of a DEAD session is in a Claude Code background session, the system MUST NOT launch Claude Code on it without first stopping it. According to the option `claude-manager-resume-stop-running`, it SHALL offer to stop it (`ask`), stop it without asking (`t`) or not stop it (`nil`). The check does not open additional ssh connections when there is no background session.

#### Scenario: The conversation is in the background on the remote
- **GIVEN** a DEAD remote session whose conversation is in a Claude Code background session with short id `51fa75a2` on the host
- **WHEN** the user resumes it
- **THEN** the system asks whether to stop the background session `51fa75a2` in order to resume it here

#### Scenario: The user declines to stop the background session
- **GIVEN** a DEAD remote session whose conversation is in a background session with short id `51fa75a2` on the host
- **WHEN** the user resumes it and answers no
- **THEN** the system shows a message saying that the conversation is still in the background on the host and that it is opened with `claude attach 51fa75a2`
- **AND** Claude Code is not launched, the background session keeps running and the session is still DEAD

#### Scenario: The user agrees to stop the background session
- **GIVEN** a DEAD remote session whose conversation is in a background session on the host
- **WHEN** the user resumes it and answers yes
- **THEN** the background session stops before Claude Code is launched
- **AND** a terminal opens with the same conversation and the session moves to IDLE

#### Scenario: Stop the remote background session without asking
- **GIVEN** the option `claude-manager-resume-stop-running` is `t` and a DEAD remote session whose conversation is in a background session on the host
- **WHEN** the user resumes it
- **THEN** nothing is asked, the background session stops and then a terminal opens with the same conversation

#### Scenario: Never stop the remote background session
- **GIVEN** the option `claude-manager-resume-stop-running` is `nil` and a DEAD remote session whose conversation is in a background session with short id `51fa75a2` on the host
- **WHEN** the user resumes it
- **THEN** nothing is asked and the system shows the message saying that the conversation is still in the background on the host and that it is opened with `claude attach 51fa75a2`
- **AND** Claude Code is not launched, the background session keeps running and the session is still DEAD

#### Scenario: The background session does not stop
- **GIVEN** a DEAD remote session whose conversation is in a background session that does not stop within 10 seconds
- **WHEN** the user resumes it and agrees to stop it
- **THEN** the system shows a message saying that it could not stop it
- **AND** Claude Code is not launched and the session is still DEAD

#### Scenario: Another conversation in the background
- **GIVEN** a DEAD remote session and, on the host, background sessions only of other conversations
- **WHEN** the user resumes it
- **THEN** nothing is asked and the session is resumed as always

#### Scenario: Claude Code does not report background sessions
- **GIVEN** a host whose Claude Code does not support `claude agents --json` or whose response cannot be read
- **WHEN** the user resumes a DEAD remote session
- **THEN** the session is resumed as before this change, with no error for that reason

### Requirement: Resume the continuation of a remote conversation
If Claude Code continued the conversation of a DEAD remote session in another conversation, as `/background` does, the system SHALL treat that continuation as the session's conversation: it checks whether it is still in the background, and it is the one that is resumed. If the continuation has no turns, the previous conversation SHALL be resumed. The check MUST NOT open additional ssh connections.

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
- **GIVEN** a DEAD remote session whose continuation has turns and is no longer in the background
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
- **GIVEN** a DEAD remote session whose conversation has turns later than its move to the background
- **WHEN** the user resumes it
- **THEN** that conversation is resumed and not the continuation

#### Scenario: The user declines to stop the continuation
- **GIVEN** a DEAD remote session whose continuation is still in the background on the host
- **WHEN** the user resumes it and answers no
- **THEN** Claude Code is not launched, the continuation keeps running and the session is still DEAD
- **AND** if they resume it again, the system asks again

#### Scenario: Unreadable transcript
- **GIVEN** a DEAD remote session whose transcript does not exist or cannot be read
- **WHEN** the user resumes it
- **THEN** the saved conversation is resumed, with no error for that reason

#### Scenario: A single question for the same background session
- **GIVEN** a DEAD remote session whose only live conversation on the host is a background session that runs as `claude --session-id ID`
- **WHEN** the user resumes it and agrees to stop it
- **THEN** no additional question is asked about an active process of the conversation

### Requirement: Keychain password typed at launch
When a launch has a keychain password, the system SHALL type it in the terminal of the session at most once, only when the host asks for the password of the keychain, and before Claude Code starts. If the host does not ask within 30 seconds, the system SHALL forget it without typing it. The password MUST NOT travel through the event channel.

#### Scenario: The host asks for the password at launch
- **GIVEN** a launch with a correct password on a macOS host whose keychain is locked
- **WHEN** the host asks for the password of the keychain in the terminal
- **THEN** the system types it once and Claude Code starts authenticated
- **AND** the password is not seen in the terminal

#### Scenario: The host does not ask
- **GIVEN** a launch with a password on a host that shows no request for it
- **WHEN** 30 seconds pass
- **THEN** nothing has been typed in the terminal and nothing is typed if the request appears later

#### Scenario: The user answers first
- **GIVEN** a launch whose password has not been typed yet
- **WHEN** the user types in the terminal of the session
- **THEN** the system forgets the password and types nothing later

#### Scenario: The request appears again
- **GIVEN** a session whose password was already typed
- **WHEN** the same text of the request appears again in its terminal, for example written by Claude Code
- **THEN** nothing is typed

#### Scenario: The keychain cannot be unlocked at launch
- **GIVEN** a password that worked when it was checked
- **WHEN** the host refuses it at launch
- **THEN** Claude Code does not start, the terminal says that the keychain could not be unlocked, the row moves to DEAD and the password is forgotten
