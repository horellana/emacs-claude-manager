## MODIFIED Requirements

### Requirement: Content of each row
Each row of the panel SHALL show the state, the name, the tags, the time elapsed since the session's last state change, the current tool, the active subagents, the context used, the worktrees of the repo and the host.

#### Scenario: Row of an active session
- **GIVEN** a local session named "Fix parser" with tag `aoc-2026` that moved to TRABAJANDO 10 seconds ago
- **WHEN** the user looks at the panel
- **THEN** its row shows the state TRABAJANDO, the name "Fix parser", the tag `aoc-2026`, a time of about 10 seconds and the host `local`

#### Scenario: Worktrees column in the header
- **WHEN** the user opens the panel
- **THEN** the header includes the `WT` column

## ADDED Requirements

### Requirement: Repo worktrees
The row of a live session SHALL show how many Claude Code worktrees the git repo of its directory has and the total disk space they take, as `<n> <size>` (for example `3 1.2G`), with units of 1024. Only worktrees registered in git under `<repo>/.claude/worktrees/` that are not marked as prunable count. All the sessions of the same repo on the same host MUST show the same value.

#### Scenario: Repo with Claude Code worktrees
- **GIVEN** a session in a repo with two worktrees in `.claude/worktrees/` that take 1 GiB and 200 MiB
- **WHEN** its worktrees are computed
- **THEN** the row shows `2 1.2G`

#### Scenario: Two sessions of the same repo
- **GIVEN** two live sessions in the same repo and the same host, one in the main directory and the other inside one of its worktrees
- **WHEN** its worktrees are computed
- **THEN** both rows show the same number and the same size

#### Scenario: Same directory on different hosts
- **GIVEN** a local session and a remote one whose repo has the same path
- **WHEN** its worktrees are computed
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
- **WHEN** a session moves to MUERTA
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
- **GIVEN** a visible panel and sessions in ESPERA without new events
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
