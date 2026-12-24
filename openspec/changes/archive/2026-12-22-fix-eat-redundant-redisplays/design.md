# Design

## Context

In PGTK Emacs, `pgtk_frame_up_to_date` queues the repaint of the whole widget on every redisplay (`src/pgtkterm.c`, Emacs 31.1). The cost depends on the pixels of the window, not on what changed.

With eat 0.9.4, each output of a session produces three redisplays:

1. Emacs reads the pty, calls `eat--filter` and redraws (`src/process.c`, `redisplay_preserve_echo_area (12)`). The filter only queues, so there is nothing new to show.
2. Between 8 and 33 ms later (`eat-minimum-latency`, `eat-maximum-latency`), a timer processes the queue.
3. At 0.1 s (`eat-shell-prompt-annotation-correction-delay`), another timer corrects the prompt annotations. eat schedules it even though `eat-enable-shell-prompt-annotation` is nil, as in our sessions.

## Goals / Non-Goals

**Goals:**
- One redisplay per read, in visible and hidden sessions.

**Non-Goals:**
- Reducing the cost of each repaint, which belongs to PGTK Emacs.
- Speeding up scrolling: each step is a full repaint and measured about 30 ms with and without this change.
- Limiting how often Claude Code writes.

## Decisions

1. **Zero latencies in the session buffer.** With `eat-minimum-latency` and `eat-maximum-latency` at 0, `eat--filter` processes the output immediately and the redisplay of the read already shows it. Rejected alternatives:
   - Raising the latencies to batch more: Emacs redraws on every read anyway, so it only removes some of the redisplays and adds delay.
   - An own filter or an advice: depends on eat internal functions.

2. **`eat-shell-prompt-annotation-correction-delay` at 3600 s in the session buffer.** eat offers no way to not schedule that timer. Each new output cancels and reschedules it, and eat cancels it when the process ends. In a quiet session it fires at most once, after one hour, and does nothing.

3. **Only public options, with `setq-local`**, next to those that `claude-manager-host-start` already sets before `eat-exec`. The global values do not change.

## Risks / Trade-offs

- [A large redraw arrives in several reads and is seen half done] → there may be somewhat more flicker, because eat no longer batches. It has not been checked visually: the manual test covers it. If it is annoying, only decision 1 is reverted and 2 is kept, which on its own lowered CPU from 72 % to 51 % in the same reproduction.
- [eat processes the output on every read, and each pass costs more the longer the history is, which is unlimited] → in batch, without repainting, a burst of 2,000 lines with 10,000 lines of history takes longer than before (0.15 s → 0.87 s, one run). In PGTK the repaint that is saved weighs more: a burst of 400 lines went down from 0.9 s to 0.5 s without history and from 1.1 s to 0.7 s with 10,000 lines (2 simultaneous pairs per case, 3490×1931 window). With more history, in small windows or in `emacs -nw` the balance has not been measured.
- [An eat error while processing the output now happens in the process filter and not in a timer] → Emacs makes the `process-error-pause-time` pause. It requires a failure in eat or in a user hook.
- [If the buffer is killed, the 3600 s timer may stay alive until it fires] → it checks that the buffer is still alive and does nothing.

## Migration Plan

There is no data or options to migrate. Live sessions stay as they are until they are relaunched or resumed. To revert, reverting the commit is enough.
