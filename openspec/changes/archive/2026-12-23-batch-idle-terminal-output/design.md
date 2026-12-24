# Design

## Context

Emacs does a redisplay after each read from a process. `fix-eat-redundant-redisplays` set eat's latencies to 0 for that reason, and ruled out raising them because "Emacs redraws on each read anyway". What was missing was measuring how much that redisplay costs if the buffer has not changed: very little.

Measured on 2026-12-23 with Emacs PGTK 31.1 (with the local damage patch), eat 0.9.4, a headless sway at 3840x2128 and a fake program that writes a frame 20 times per second. The two variants were alternated in the same process. % of one core, mean (minimum-maximum):

| Case | Latencies at 0 | Prototype of this design | Rounds |
|---|---|---|---|
| 1 visible terminal | 40.4 (37.9-43.1) | 12.0 (10.6-13.4) | 6 of 3 s |
| 4 terminals, 1 visible | 45.6 (41.3-50.4) | 22.6 (21.7-23.6) | 6 of 3 s |
| 1 visible, 5000 lines of history | 41.0 (38.4-44.1) | 13.2 (12.1-14.2) | 5 of 2.5 s |
| 1 hidden, 5000 lines of history | 23.6 (21.3-24.6) | 7.5 (6.9-7.9) | 5 of 2.5 s |

The echo of a key after idling took 11 ms on average with latencies at 0, 142 ms with a fixed 0.2 s and 9 ms with the prototype (5 keys per case).

Two costs belong to eat and occur on each pass: it sets text properties again over the whole buffer, so it grows with the history, and it calls `recenter`.

## Goals / Non-Goals

**Goals:**
- Fewer eat passes and fewer redisplays when nobody is typing.
- The same echo as today while typing.

**Non-Goals:**
- Making each eat pass cheaper (text properties, `recenter`). That belongs to eat.
- Limiting the history.
- Preventing Emacs from waking up on each read.

## Decisions

1. **Change eat's two latencies on each read.** The function that already filters the arguments of the process filter (`claude-manager-host-eat--row-only-rewriter`) sets, in the session buffer, `eat-minimum-latency` and `eat-maximum-latency` before eat reads them: 0 if there was input less than 1 s ago, if batching is disabled or if the text carries a query; otherwise, the interval. With latency 0, eat processes everything pending at once and in order. No timer is needed to go back to idle, because it is decided on read. Rejected alternatives:
   - Fixed latencies of 0.2 s: they ruin the echo.
   - Our own queue in front of eat: it measured the same CPU and requires maintaining a second queue, its flush on exit and its timer.
   - Stopping reading the pty during the interval: it also saves the wakeups, especially in hidden sessions (11.7 % → 4.4 % with four). But it would slow Claude Code down when it writes a lot, because the pty fills up.
   - `process-adaptive-read-buffering`: its wait is too short for this cadence. It was not measured.

2. **Detect input in the terminal's `input-function` parameter.** Keys, pasting and clicks go through it. The function that `eat-exec` sets is wrapped, and it only notes the time. Replies to queries and, if the program asks for it, mouse movements over the window also go through it: they open one second of immediate mode, which does no harm. A program that queried the terminal more than once per second would never be batched; in the manual test, Claude Code did not.

3. **Recognize queries by their shape**, with the tail of the previous read for split ones. They are the ones eat 0.9.4 answers, except the history one of its shell integration (OSC 51), which Claude Code does not use: DA (`c`), DSR (`n`), graphics attributes (`CSI ? … S`), colors (OSC 10 and 11 with `?`) and clipboard (OSC 52 with `?`). Those that eat does not answer are not affected. An extra match only brings an update forward. An unrecognized query takes at most one interval.

4. **Cancel eat's timers before its sentinel and in `kill-buffer-hook`.** Checked with eat 0.9.4: when a process ends with no pending output, the sentinel schedules another correction timer and cancels only that one, so the previous one stays alive for up to an hour. When killing the buffer with pending output, the queue one remains. With only the buffer hook the first one still remains. The two timers of our own that adjust the size after startup (0.3 and 2 s) are also cancelled, if the session ends earlier.

5. **Option `claude-manager-idle-output-interval`**, a number of seconds or `nil`. It is consulted on each read, so it applies to open sessions. A value that is not a number counts as `nil`: `setopt` only warns and, without that guard, each read would fail and the screen would stay frozen. The second of immediate mode is a constant.

### Dependencies on eat

| What | Type | If eat changes it |
|---|---|---|
| `eat-minimum-latency`, `eat-maximum-latency` | Public options | Without them there is no batching |
| That they are read on each call to the filter | Behavior, undocumented | The echo could be delayed; a test detects it |
| `eat-term-parameter` with `input-function` | Public API | Input would not be detected; a test detects it |
| `eat--process-output-queue-timer`, `eat--shell-prompt-annotation-correction-timer` | Internal | A timer with no effect would stay alive, as today |

The internal variables are read only if they exist and contain a timer, so that a name change does not raise an error.

## Risks / Trade-offs

- [Claude's text advances in 0.2 s jumps while the user is only watching] → The option allows shortening the interval or removing it. It is judged in the manual test.
- [If the window size changes with output pending, eat resizes before processing it] → It already happens with eat's normal latencies, with less margin. Claude Code redraws when the size changes. It is checked in the manual test.
- [If a future eat answers a query we do not recognize, and the process ends with it pending, eat tries to answer a dead process and its sentinel fails, so the session would not be marked as finished] → With eat 0.9.4 it can only happen with the shell history query (OSC 51), which Claude Code does not use. When upgrading eat the list has to be reviewed.
- [The measurements use a fake program, not Claude Code] → The manual test includes a real session. The measured savings are not extrapolated.
- [The noise between rounds reaches 9 points] → They are compared by alternating and with minimum and maximum.

## Migration Plan

There is no data to migrate. Sessions opened before updating remain unbatched until they are resumed. To go back without changing version, set `claude-manager-idle-output-interval` to `nil`.
