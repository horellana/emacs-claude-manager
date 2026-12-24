# Tasks

## 1. Batch the output when idle

- [x] 1.1 Add `claude-manager-idle-output-interval` and set eat's latencies on each read according to the last input (decisions 1, 2 and 5), and fix the comment that explains the latencies at 0. Verify with tests: when idle an output is shown when the interval expires and not before; after a key, a paste or a click it is shown on read, with the pending one ahead of it; after one second it is batched again; typing in one session does not affect another; `nil` disables it in an already open session; the global values and the other eat terminals do not change. Review the existing tests that require immediate drawing (`redisplay T1` to `T4`) according to the new spec.
- [x] 1.2 Process the terminal queries at once (decision 3). Verify with tests that each type of query eat answers is answered without waiting, whole and split at any point, and that the cursor position takes the pending output into account.
- [x] 1.3 Verify with tests that an output with colors, movements, titles and UTF-8, cut at random points with a fixed seed, leaves the same text, faces and titles with and without batching, and that the last output appears when the process ends right away.
- [x] 1.4 Document the option in `README.md`, with the visible effect and how to disable it.

## 2. Timers

- [x] 2.1 Cancel eat's timers before its sentinel and on killing the buffer (decision 4). Verify with tests that none remains when killing from the panel, killing the buffer or the process exiting, with and without pending output, and that there is no error if the internal variables do not exist.

## 3. Final check

- [x] 3.1 Run `nice -n 20 make compile`, `lint` and `test` inside `guix shell --pure -m manifest.scm` and verify that they pass without warnings.
- [x] 3.2 Repeat the design's measurements with the final code, in a separate Emacs without Claude sessions and with the same load and size: visible, hidden, four sessions and everything quiet, alternating the default interval and `nil` in at least 6 rounds. Note mean, minimum and maximum, and the echo of a key.
  - Result (2026-12-23): patched Emacs PGTK 31.1, eat 0.9.4, headless `sway` at 3840x2128, fake program at 20 frames per second, 6 alternating rounds of 2 or 2.5 s. % of one core, mean (minimum-maximum):

    | Case | `nil` | 0.2 s |
    |---|---|---|
    | 1 visible | 41.6 (37.7-43.7) | 12.9 (11.3-13.9) |
    | 1 hidden | 3.2 (3.1-3.5) | 3.1 (3.0-3.3) |
    | 4, 1 visible | 46.2 (43.4-49.0) | 22.8 (20.6-25.5) |
    | 1 visible, 5000 lines | 49.8 (48.9-51.0) | 16.4 (11.1-20.1) |
    | 1 hidden, 5000 lines | 25.3 (24.2-26.4) | 8.1 (7.6-8.8) |
    | 4 quiet, 1 visible | 0.0 (0.0-0.0) | 0.0 (0.0-0.1) |

    Echo of a key after idling, two batches of 8: 9.2 and 8.7 ms on average with `nil`; 9.7 and 12.0 ms with 0.2 s (maximum 18.6 ms). Measured before adding the guard for values that are not numbers, which does not change these cases.
- [x] 3.3 Manual test with real sessions, one local and one on `mac`: type while Claude works, paste, click, use the wheel, change the window size, `C-g`, and see that the state, the title and the panel keep working. Repeat typing and watching in `emacs -nw`. Note the result and whether the 0.2 s jumps are bothersome.
  - Result (2026-12-23, Claude Code 2.1.355 locally and the one on `mac`): **passes** in graphical Emacs and in `emacs -nw`. While watching, output is batched (0.2 s); on typing and pasting, the echo comes out at once; afterwards it is batched again. The wheel, the click, the size change, `C-g`, the state, the title and the panel work, and on exit no timer remains. Claude Code wrote between 2 and 7 times per second, not 20, so with these sessions the savings are smaller than the one measured above. The keys were sent by program: whether the 0.2 s jumps are visually bothersome is for the user to judge.
