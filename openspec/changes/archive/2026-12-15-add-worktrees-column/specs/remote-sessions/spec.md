## MODIFIED Requirements

### Requirement: Emacs does not block with remote sessions
Receiving events from remote sessions, reading their title, computing their worktrees and redrawing the panel MUST NOT do synchronous I/O with the remote host.

#### Scenario: Slow host while reading the title
- **GIVEN** a remote session whose host takes several seconds to respond
- **WHEN** Claude Code finishes a turn and its title is read
- **THEN** the user can keep editing in another buffer without perceptible pauses

#### Scenario: Slow host while computing worktrees
- **GIVEN** a remote session whose host takes several seconds to respond
- **WHEN** the worktrees of its repo are computed
- **THEN** the user can keep editing in another buffer without perceptible pauses

## ADDED Requirements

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
