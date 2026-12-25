# Development

```sh
guix shell --pure -m manifest.scm -- make -j4 test    # everything except benchmarks, in parallel
guix shell --pure -m manifest.scm -- make test-serial # the same in a single Emacs (for debugging)
guix shell --pure -m manifest.scm -- make test-unit   # no integration, slow or bench tests
guix shell --pure -m manifest.scm -- make test-bench  # measurements only
guix shell --pure -m manifest.scm -- make compile     # byte-compile with warnings as errors
```

`make test` launches one Emacs per `test/*-test.el` file; with `-jN` they run in
parallel. Each file writes its log to `test/.logs/<file>.log` and at the end they
are joined in `test/.logs/all.log`. If a file fails, the others still run and
`make test` ends with an error. `make test-serial` is the old way of running them,
all the tests in a single process.

The tests never run the real `claude`: they use a fake backend and a fake `claude`,
so they do not consume the subscription. Remote sessions are tested with a fake
`ssh` (`test/bin/ssh-stub`), which needs `netcat-openbsd` and `openssh`, already
included in `manifest.scm`.

There are also two optional tests against a real SSH host. They are skipped unless you
define `CLAUDE_MANAGER_TEST_SSH_HOST`; the host must accept `ssh -o BatchMode=yes` with
your keys and have the remote programs:

```sh
CLAUDE_MANAGER_TEST_SSH_HOST=mac guix shell --pure \
  --preserve='^(CLAUDE_MANAGER_TEST_SSH_HOST|SSH_AUTH_SOCK)$' \
  -m manifest.scm -- make test-ssh
```

`--preserve` is needed because `--pure` drops the variables, and the tests would be
skipped.

- One checks the preflight check and the delivery of events through the forwarded socket,
  without launching `claude`. On a Mac, that check tries to unlock your keychain without a
  password, as it does before every remote session; a locked keychain stays locked.
- The other checks that the keychain password is typed at launch. It only runs on a
  macOS host. It creates a throwaway keychain with an invented password in a
  `/tmp/cm-keychain.XXXXXX` directory of the host, launches a fake `claude` with a right
  password, a wrong one and the keychain already open, and deletes it all at the end.
  It never uses, unlocks or locks your own keychain.

If Emacs is killed halfway through the second one, clean up on the host, with the real
name of the directory:

```sh
security delete-keychain /tmp/cm-keychain.XXXXXX/t.keychain-db
rm -rf /tmp/cm-keychain.XXXXXX
```

## Writing tests

- `:slow` marks only the five tests that measure a real production timeout
  (resuming, stop script, remote cleanup, preflight check and remote title). The
  rest use short values with `let`: the timing variables are internal `defvar`s that
  the tests shorten this way. A test checks the relations between the default
  values, so do not change one without going through it.
- `claude-manager-test-with-clock` installs a fake clock and also a fake timer
  queue. Production one-shot timers must go through `claude-manager-run-at`,
  `claude-manager-cancel-timer` and `claude-manager-timer-pending-p`. Tests advance
  time with `claude-manager-test-advance-clock`.
  `claude-manager-test-with-real-timers` is reserved for the tests that measure a
  real timeout or a timer gap (`:slow`, `:ssh` and the pipeline responsiveness one)
  and for those of the macro itself.
- `claude-manager-create` and `claude-manager-resume` finish through CALLBACK: a test
  that needs the launched session uses `claude-manager-test-launched`, which waits for
  the operation and fails if it does not end in `ok`. A static test rejects using the
  return value as a session.
- Another static test forbids, in production, the calls that block Emacs
  (`sleep-for`, `sit-for`, `accept-process-output`, `call-process`, `process-file`,
  `shell-command`…) and minibuffer prompts outside the user's commands.
- A test file does not `require` another one. Shared code goes in
  `test/*-helper.el`; a test checks this.

## Hook fields

The package registers 14 hooks: `UserPromptSubmit`, `PreToolUse`, `PostToolUse`,
`PostToolUseFailure`, `PermissionRequest`, `Notification`, `Stop`, `StopFailure`,
`Interrupt`, `SessionEnd`, `SubagentStart`, `SubagentStop`, `Elicitation` and
`ElicitationResult`. This table has the fields of the payloads captured in
`test/fixtures/hooks/`, and `background_tasks` of `SubagentStop`, seen in a real
session; there is no capture of `PostToolUseFailure` or `StopFailure`.
`bin/claude-manager-hook` sends Emacs only what it lists, and
`claude-manager-events.el` validates it.

| Field | Events | Used for, or why it is ignored |
|-------|--------|--------------------------------|
| `hook_event_name` | all | The state of the session. |
| `session_id` | all | The conversation that `R` resumes, and detecting a change of conversation. |
| `transcript_path` | all | `Ctx`, and the fallback title. |
| `cwd` | all | Not sent: not needed, the package already has the session's directory. |
| `prompt_id` | all captured but `SubagentStart`, `SubagentStop` | Not sent: not needed, the package does not show it. |
| `permission_mode` | `UserPromptSubmit`, `PreToolUse`, `PostToolUse`, `PermissionRequest`, `Stop`, `Interrupt`, `SubagentStart`, `SubagentStop` | Not sent: not needed, the package does not show it. |
| `effort.level` | `PreToolUse`, `PostToolUse`, `PermissionRequest`, `Stop`, `Interrupt` | Not sent: not needed, the package does not show it. |
| `model` | `PreToolUse`, `PostToolUse`, `PermissionRequest`, `Stop`, `Interrupt` | Not sent: the model used to pick a configured window is read from the transcript. |
| `context_window.context_window_size` | `PreToolUse`, `PostToolUse`, `PermissionRequest`, `Stop`, `Interrupt`; also `SubagentStop`, though its capture lacks it | The window behind the `Ctx` percentage. Only that of the main conversation is kept. |
| `agent_id` | `SubagentStart`, `SubagentStop`, and events that come from a subagent | `Sub`, and who is asking for a permission. |
| `agent_type` | `SubagentStart`, `SubagentStop` | Not sent: not needed, the package does not show it. |
| `tool_name` | `PreToolUse`, `PostToolUse`, `PermissionRequest` | The `Tool` column (from `PreToolUse` and `PermissionRequest`). |
| `tool_input` | `PreToolUse`, `PostToolUse`, `PermissionRequest` | Not sent: not needed, the package does not show it. |
| `tool_response` | `PostToolUse` | Not sent: not needed, the package does not show it. |
| `tool_use_id` | `PreToolUse`, `PostToolUse` | Not sent: `PermissionRequest` lacks it (see below). |
| `duration_ms` | `PostToolUse` | Not sent: not needed, the package does not show it. |
| `permission_suggestions` | `PermissionRequest` | Not sent: not needed, you answer in the terminal. |
| `prompt` | `UserPromptSubmit` | Not sent: not needed, the package does not show it. |
| `notification_type` | `Notification` | `permission_prompt`, `elicitation_dialog` and `elicitation_url_dialog` mean `PERMISSION`; `idle_prompt` ends a `WORKING` left over; the others change nothing. |
| `message` | `Notification`, `Elicitation` | Not sent: not needed, the package does not show it. |
| `stop_hook_active` | `Stop` | Not sent: not needed, the package does not use it. |
| `last_assistant_message` | `Stop` | Not sent: not needed, the package does not show it. |
| `background_tasks` | `Stop`, `SubagentStop` (the one that ends is still in it) | Sent as two counts: `pending_agents` (`type` `subagent` or `workflow`) and `pending_tasks` (the rest). Only `Stop` and `StopFailure` use them. |
| `background_tasks[].type` | as above | Decides which of the two counts the task adds to. |
| `background_tasks[].id`, `status`, `description`, `command`, `agent_type` | as above | Not sent: the texts of the tasks are not needed, and the line stays short. |
| `session_crons` | `Stop` | Not sent: a scheduled wake-up does not mean that something is running. |
| `reason` | `Interrupt`, `SessionEnd` | Sent, but nothing reads it: the event alone decides. |
| `source` | `Interrupt` | Not sent: not needed, the package does not use it. |
| `via` | `Interrupt` | Not sent: not needed, the package does not use it. |
| `mcp_server_name` | `Elicitation`, `ElicitationResult` | Not sent: not needed, the package does not show it. |
| `mode` | `Elicitation`, `ElicitationResult` | Not sent: not needed, every mode is treated the same. |
| `requested_schema` | `Elicitation` | Not sent: not needed, you fill in the form in the terminal. |
| `action` | `ElicitationResult` | Not sent: accepting, declining and closing are treated the same. |
| `content` | `ElicitationResult` | Not sent: not needed, the package does not show it. |

`PermissionRequest` has no `tool_use_id`, which is why the dialogs of one
conversation cannot be told apart by event. When Claude Code adds fields, capture
the fixtures again and update this table.

## Performance

The benchmark in `bench/` compares how much the package costs in two versions of the
code: it opens a PGTK Emacs in a compositor without a screen (`weston`), animates the
terminals with a fake program and measures. It only works on Linux.

It only loads the session terminal: it does not detect regressions in the panel, the
hooks or the helper processes. As for events, the weekly workflow measures only their
delivery.

```sh
guix shell --pure -m bench/manifest.scm -- make bench REF=origin/main
```

It compares your working tree, including what is not in a commit, against `REF`
(`origin/main` by default). It does not open windows on your desktop. The first time,
Guix compiles Emacs with `bench/pgtk-damage.patch`, which takes more than half an hour.
After that, each comparison with its 6 rounds takes about 10 minutes. It is best not to
use the machine much while it measures.

To shorten it, in exchange for a less reliable result, pass options in `BENCH_ARGS`:
`--rounds N` (fewer rounds) and `--scenario NAME` (only that scenario; it can be
repeated):

```sh
guix shell --pure -m bench/manifest.scm -- \
  make bench BENCH_ARGS='--rounds 3 --scenario visible --scenario "4, 1 visible"'
```

### Reading the table

| Scenario       | What it measures                                                |
|----------------|-----------------------------------------------------------------|
| `visible`      | CPU with one visible terminal, animated 20 times per second     |
| `4, 1 visible` | CPU with four animated terminals and one in view                |
| `hidden 5000`  | CPU with one hidden terminal and 5000 lines of history          |
| `still`        | CPU with a terminal that does not change                        |
| `echo idle`    | Milliseconds until the echo of a key pressed after idling shows |
| `echo typing`  | The same while typing continuously                              |

The CPU is that of Emacs, as a percentage of one core. In every scenario, more is
worse: a positive `difference` means that your tree costs more.

- `base` and `new`: the median of the rounds of `REF` and of your tree.
- `difference`: each round measures both versions; it is the median of `new` minus
  `base` in each round.
- `min` and `max`: the smallest and the largest difference in a round.
- `reads/s` and `draws/s`: how many times per second Emacs read the output of the
  terminals and `eat` redrew them, in your tree. They are not measured in the echo
  scenarios.
- `result`: `worse` if the difference reaches the margin: 1 point of CPU (0.5 in
  `still`) or 1 ms of echo.

The margins come from the noise measured in CI. A laptop is noisier: before believing
a `worse`, also look at `min` and `max`. The numbers of two machines are not
comparable with each other.

A slowdown is only marked in the table; `make bench` ends successfully. If it fails
with `broken benchmark`, it could not measure (for example, the code does not compile or
there were too many invalid rounds): it says nothing about performance.

`possible regression` (`make` shows `Error 4`) is something else: the invalid rounds
failed only in the new version. Usually the code is so slow that it cannot be measured;
it is not a broken benchmark.

### Finding the commit of a regression

```sh
guix shell --pure -m bench/manifest.scm -- make bench-bisect GOOD=abc1234 BAD=HEAD
```

`GOOD` is a commit without the regression and `BAD` (`HEAD` by default) a descendant of
it that has it. It only looks at commits, not at uncommitted changes. It works in a
temporary clone, so it does not touch your repository. It accepts
`BENCH_ARGS='--rounds N'`.

First it compares `GOOD` with `BAD` and picks the scenario that got worse the most. Then
it uses `git bisect` over the commits that change any `.el` in the root, measuring only
that scenario; with 20 commits that is about 5 steps. A commit is bad if it loses at
least half of what `BAD` lost. In CI, searching among 7 commits took 6 min 20 s, about
90 s per step; with 20, counting the final check, it would be about 9 minutes. Locally
you have to add the first full comparison: allow about 20 minutes in total (this is an
estimate). The result can be:

- **Culprit commit**: against its parent, the loss is confirmed. A merge has to confirm
  it against all its parents.
- **Suspect commit**: the search reaches it, but the comparison with its parent does not
  confirm it or could not be done. Measure it again before acting.
- **No single commit: these candidates are left**: some commits cannot be measured and a
  list is left.
- **Inconclusive result**: no commit gets to lose half; it may be noise.

It can also answer **No regression**, **No changes in the sources** or **Search
aborted** (the benchmark is broken, or the new version cannot be measured: possible
regression).

### Benchmark tests

The pull request CI does not run them: run them when you touch `bench/`.
`make bench-test` takes around a minute and a half.

```sh
guix shell --pure -m bench/manifest.scm -- make bench-test             # without measuring
guix shell --pure -m bench/manifest.scm -- make bench-test-integration # with weston and Emacs
```

## Continuous integration

GitHub Actions (`.github/workflows/ci.yml`) runs on every pull request to `dev` and
`main`, and by hand with `workflow_dispatch`. There is one job per supported Emacs
version: `test (31.1)`, the one of `manifest.scm`, and `test (30.1)`, the minimum in
`Package-Requires`. Both use recent `eat` and `transient` from ELPA.

Emacs is installed with `purcell/setup-emacs`, the tools (`jq`, `netcat-openbsd`,
`openssh-client`, `bsdutils`, `perl`) with `apt`, and `eat` from NonGNU ELPA. CI does not
use Guix, so its dependencies may diverge from `manifest.scm`.

Each job checks that it is not running as root and runs `make compile` and
`make -j4 test`; `make lint` runs only on 31.1, because the `checkdoc` of Emacs 30 also
complains about the verb of some docstrings. Then `.github/scripts/check-skips` reads `test/.logs/all.log` and fails
if any skipped test is not listed in `.github/ci-allowed-skips`, or if the same test name
appears twice. Today that file allows only the two tests against a real SSH host, T28
(coexistence with `claude-code.el`) and the sweep of sockets with the Spanish locale,
which the runner may not have.

A prior job, `changes`, looks at which files the PR changes with
`.github/scripts/ci-changes`. If the PR only touches `openspec/`, the `test` jobs skip all
their steps and end green, without running the suite: they still exist so that the
required check reports. When the PR touches `openspec/`, the `openspec` job installs the
CLI (`@fission-ai/openspec`, version pinned in the workflow) and runs
`openspec validate --all --strict`. Any other file, including `README.md` or the workflow
itself, makes the suite run; `workflow_dispatch` always runs everything.

To allow a new skip, add the exact name of the test to `.github/ci-allowed-skips` (one
per line; blank lines and those starting with `#` are ignored) and justify it in the PR.

To reproduce it locally:

```sh
guix shell --pure -m manifest.scm -- make -j4 test \
  && .github/scripts/check-skips test/.logs/all.log .github/ci-allowed-skips
```

Branch protection of `dev` and `main` requires `test (31.1)` and `test (30.1)`:
renaming the job or removing either version from the matrix blocks every pull request
until the protection is updated too.

### Weekly performance

`.github/workflows/bench.yml` runs the [performance benchmark](#performance) on Mondays
on `main`, and by hand. It does not run on pull requests and does not block merges. It
publishes the table and the result in the run summary. Without a regression it takes
about 10 minutes.

It compares with the commit of the last run on `main` that ended successfully. If no
`.el` in the root has changed since then, it ends successfully without measuring. If
there is a regression, it looks for the commit that introduced it and fails. It also
fails if the benchmark is broken or if event delivery takes 50 ms or more at p99.

If it fails, look at the summary:

- **There is a regression**: fix or revert the commit it points to. The base does not
  advance, so it will keep failing until it is fixed. Each run looks for a single commit:
  if there were several, the next run points to another one.
- **Possible regression: the new version cannot be measured**: it does not look for the
  commit, because the others could not be measured either. Check the job log and the
  changes in the `.el` files since the base, and fix or revert the one that causes it.
- **Broken benchmark**: it says nothing about performance; check the job log. If it
  happens every week, an internal function of `claude-manager-host-eat` used by
  `bench/bench.el` may have changed so that the base can no longer be measured: adapt the
  benchmark and set a new base by hand (below).
- **No previous base** (the first time), **you want to accept a slowdown** or **set a new
  base**: launch the workflow by hand on `main` with its current commit as the base. It
  measures nothing, ends successfully and that commit becomes the base:

  ```sh
  git fetch
  gh workflow run bench.yml --ref main -f base="$(git rev-parse origin/main)"
  ```

Any manual run on `main` that ends successfully moves the base, whatever base you gave
it.

Before a delicate step to production, launch it on `dev` (also from Actions, "Run
workflow"). It does not move the base:

```sh
git fetch
gh workflow run bench.yml --ref dev -f base="$(git merge-base origin/main origin/dev)"
```

GitHub disables the crons of a public repository after 60 days without activity; they are
re-enabled by hand in the Actions tab.

## Manual test (walking skeleton)

Check with a real `claude` that the hooks reach Emacs and that your global configuration
stays intact:

1. Note the hash of your configuration:

   ```sh
   sha256sum ~/.claude/settings.json
   ```

2. In Emacs: `M-x claude-manager`, `c`, choose a directory. The session opens.
3. Type `hello` and send it. In the panel, the row moves to `WORKING` and, when the
   turn ends, to `DONE` (or to `IDLE` if you are viewing its buffer). Claude must
   not notice any wait because of Emacs.
4. Repeat `sha256sum ~/.claude/settings.json`: the hash must be identical to the one in
   step 1.
