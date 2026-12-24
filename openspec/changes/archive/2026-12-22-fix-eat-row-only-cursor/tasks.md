# Tasks

## 1. Cursor position

- [x] 1.1 In `claude-manager-host-eat.el`, rewrite the output of each session's process according to decisions 1 to 3 of the design. Verify with tests: (a) `ESC[nH` and `ESC[nf` leave the cursor in row `n`, column 1; (b) the same with the sequence split at any point between two reads; (c) `ESC[H`, `ESC[n;mH`, `ESC[;mH`, private sequences and those with another letter pass through intact; (d) the held-back state of one session does not reach another; (e) an eat terminal unrelated to claude-manager does not change. The existing tests stay green.

## 2. Integrated verification

- [x] 2.1 Run the full `make test`, `make lint` and `make compile`. Verify that there are no new failures.
- [x] 2.2 Manual test against the Mac: resume in Emacs a remote session that looked garbled. Verify that it is drawn correctly on resume, after several turns and on changing the window size, and that scrolling the conversation responds.
