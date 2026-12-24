# Design

## Context

- The current columns are fed by two sources:
  - hook events: Herr. and Sub;
  - best-effort reads triggered by `Stop`: Ctx, which remotely is read over ssh without TRAMP.
- The in-memory state of each session lives in the `claude-manager-session` struct (`tool`, `subagents`, `context`), in `claude-manager-model.el`.
- `claude-manager-remote--run` (`claude-manager-remote.el`) runs a command over ssh (`BatchMode=yes`, `ConnectTimeout`), but **waits synchronously** with an `accept-process-output` loop, up to 10 s.
  - It is used by the preflight, `--verify-password` and `claude-manager-core--end-orphan`, all three inside interactive commands.
  - It is no good for event-triggered work.
- `claude-manager-remote--login-command` wraps an `sh` script to run it with the remote host's login PATH.
- Claude Code (2.1.347) creates its worktrees in `<repo>/.claude/worktrees/`.

The rules for what is counted and when are in `specs/session-panel/spec.md` and `specs/remote-sessions/spec.md`.

## Goals / Non-Goals

**Goals:**
- A single asynchronous execution path, the same for local and remote, for the worktrees computation.
- The event handler only marks repos and schedules work. No `du` or ssh runs inside the handler.
- An asynchronous ssh core on which the synchronous `--run` is reimplemented, without changing its contract.

**Non-Goals:**
- Migrating the preflight, `end-orphan` and the password verification to callbacks. It will go in another change.
- Persisting the `WT` value across Emacs restarts. It is in-memory state, like Ctx.
- Watching the file system (inotify or fswatch).

## Decisions

### D1. Pull with a script, not `WorktreeCreate`/`WorktreeRemove` hooks
In Claude Code, `WorktreeCreate` and `WorktreeRemove` **replace** the creation and deletion of worktrees: the hook must create the worktree and print its path. Injecting them through `--settings` would make us responsible for `git worktree add` in every session, which breaks "`claude` unmodified".

**Rejected alternatives:**
- **Reading `tool_response` of `PostToolUse` for `EnterWorktree` or `Agent`.** It is an internal format, requires extending the hook's jq filter and does not survive `--resume` or deletions done outside Claude.
- **Chosen: query git.** git is asked for the existing worktrees every time it is needed.

### D2. A POSIX `sh` script identical locally and remotely
A constant with a script that receives `dir` and writes prefixed lines:

```
cd "$dir" 2>/dev/null || exit 3
command -v git >/dev/null 2>&1 || exit 4
git rev-parse --is-inside-work-tree >/dev/null 2>&1 || { echo NOREPO; exit 0; }
common=$(git rev-parse --path-format=absolute --git-common-dir 2>/dev/null) || exit 5
# main repo = parent directory of $common when it ends in /.git
git worktree list --porcelain  -> blocks are filtered in sh whose path starts with
                                  "$top/.claude/worktrees/" and that have no "prunable" line
du -sk -- w1 w2 ...            -> ONE invocation (hardlinks between worktrees count once)
output:
COMMON <absolute path of git-common-dir>
WT <kb> <path>              (one per worktree)
INSIDE <path of the worktree that contains $dir, if any>
NOREPO                      (dir is not in a git repo: empty cell, not a failure)
```

With the `resolve` argument, the script only writes `COMMON` (or `NOREPO`) and does not run `du`. See D4.

- Locally it runs with `sh -c`. Remotely it is wrapped with `claude-manager-remote--login-command` and launched over ssh.
- `du -sk` and `git worktree list --porcelain` give the same output on GNU and on BSD/macOS. `-b`, `--apparent-size`, `-h` and `realpath` are not used.
- The `*` mark does not come from `INSIDE`, because the computation is launched only once per repo from the directory of a single session. It is obtained by comparing each session's directory with the counted `WT` paths: the directory equals one of them or is inside it. Locally they are compared after `file-truename`. `INSIDE` remains as diagnostic data.

**Rejected alternative:** listing `.claude/worktrees/` with `ls`. It would count orphan directories that git no longer recognizes and would not detect the prunable ones.

**Pending verification in tests:** the format of a single-invocation `du -sk` on macOS. If BSD `du` returns the paths with a different normalization, they are matched by order and not by name.

**Version requirement:** `--path-format=absolute` requires git ≥ 2.31. If `rev-parse` fails, the script ends with code 5, which is shown as `?`. No alternative is attempted for old gits.

### D3. Asynchronous core `claude-manager-remote--run-async`
`(claude-manager-remote--run-async REMOTE COMMAND INPUT TIMEOUT CALLBACK)`:
- Does `make-process` with a sentinel and a timeout timer.
- Calls `CALLBACK` exactly once, with `(EXIT STDOUT STDERR)`. `EXIT` is nil if there was a timeout, and in that case the process is killed.
- With `REMOTE` nil it runs `COMMAND` locally with `sh -c`, so local and remote share the same code.
- Returns the process, so it can be cancelled.

`claude-manager-remote--run` becomes a wrapper that calls `--run-async` and waits with `accept-process-output` until the callback runs. It keeps its signature, its return value and the use of `claude-manager-remote--preflight-timeout`, which `--end-orphan` rebinds to 15 s. The existing preflight, `end-orphan` and password tests protect that contract without modifying them.

**Rejected alternatives:**
- **A separate asynchronous function, leaving `--run` as it is.** There would be two ssh implementations to maintain.
- **Migrating the callers now.** Out of scope, see Non-Goals.

### D4. Cache and repo key
- **Host key:** `local`, or `(user host port)` from the remote plist.
- **Repo key:** `(host . git-common-dir)`, which is known after the first computation, from the `COMMON` line.
- **In-memory tables:**
  - `dir-key`: `(host . session dir)` → repo key;
  - `repo-state`: repo key → `(:count :kb :inside-paths :failed :running :dirty :last-run)`.
- **While the repo key** of a directory is not known, it is first resolved with a cheap call (the script with `resolve`, without `du`), and only then is the computation scheduled under the repo key. That way there are never two simultaneous computations of the same repo, not even the first time. Cost: one extra process, or ssh, the first time per directory.
  - Resolution by `(host . dir)` is not duplicated either: events that arrive while resolving only mark the directory as pending.
  - If resolution fails, the cell shows `?`. With `NOREPO`, the directory is resolved as "no repo", the cell stays empty and it is not computed again until a `g`.
- **The row looks up** its repo key. The `*` mark comes from comparing the session's directory with the counted `WT` paths (see D2), not from `inside-paths`.

### D5. Trigger, interval and concurrency
```
Stop/SubagentStop/SessionEnd event of session S (repo R)
  -> mark-dirty R                 (O(1), in the handler)
  -> run-at-time 0 -> scheduler   (deferred; the handler returns)

scheduler(R):
  running?          -> dirty=t, exit (relaunched when it ends)
  now-last < 60 s   -> single timer for last+60, exit
  otherwise         -> running=t, dirty=nil, last=now, --run-async ... 30 s

callback(R):
  ok     -> update count/kb/inside, failed=nil
  error  -> failed=t (keeps count/kb)
  running=nil; redraw panel; if dirty -> scheduler(R)
```

- `g` (`claude-manager-refresh`) calls the scheduler with `force`, which skips the interval, but not the rule of one computation at a time per repo.
- So as not to recompute the same repo twice, the refresh collects the keys of the live sessions without repeating them.
- MUERTA sessions do not trigger the computation and their cell stays empty.
- **Rejected alternative:** a periodic timer while the panel is visible. It spends `du` and ssh without real changes.

### D6. Format
- `<n> <size>` in base 1024 (`K`, `M`, `G`, `T`):
  - one decimal below 10 (`1.2G`), integer from 10 (`340M`);
  - it is rounded first and then the format and unit are chosen: 10239K gives `10M` and 1048575K gives `1.0G`;
  - plus `*` if the session is inside a worktree, and plus `?` if the last computation failed.
- `…` if there is a computation in progress and no previous value.
- Empty cell if `n = 0` (without failure), if the directory is not in a git repo, if the session is MUERTA or if it has never been computed.
- A failure with 0 known worktrees, or without a previous value, shows `?`: a failure is always visible.
- The column is called `WT`, is 8 wide and goes after Ctx and before Host.

The formatting is a pure function, tested with a table of cases.

### D7. No new mandatory dependencies
`git` and `du` are not added to the preflight or to the local dependency checks. If they are missing, the script exits with a code other than 0 and `?` is shown.

## Risks / Trade-offs

- **[Expensive `du` in huge repos]**
  - Mitigations: the 30 s timeout, a single computation per repo and the 60 s interval. In the worst case `?` is seen and there are no more attempts until the next event.
- **[Visual double counting]**
  - Two sessions of the same repo show the same size and adding them gives double. The spec accepts this behavior, and the header and the README explain it.
- **[Approximate attribution]**
  - The column says "of the repo", not "of the session". The `*` mark is the only attribution.
- **[Synchronous wrapper over an asynchronous core]**
  - `--run` waiting with `accept-process-output` can run other filters or timers during the wait. It is the same behavior as today, because the current loop already does that.
- **[Orphan process when closing Emacs]**
  - Processes are created with `:noquery t`, as today. The timeout kills the local process.
  - **Unverified:** that the remote `du` dies when ssh is cut off. Without a tty, sshd does not always send signals to the remote command, so a `du` may keep running on the host until it finishes. The cost is bounded (limited by the interval and the rule of one computation per repo), and manual test 5.2 observes it.
  - macOS support (BSD `du` and `git`) is verified only with manual test 5.2, not with automated tests.
- **[Paths with spaces or newlines]**
  - The script quotes everything. `WT` lines carry the path at the end and are parsed with `<kb>` as the first field. A worktree path with a newline is discarded.

## Migration Plan

- There is no new persisted data.
- Rollback consists of reverting the commit: the column disappears and `--run` goes back to its previous implementation with the same contract.
