# Tasks

## 1. Extra redisplays

- [x] 1.1 In `claude-manager-host-start` (`claude-manager-host-eat.el`), set in the session buffer the options of design decisions 1 and 2. Verify with tests: (a) on return from the read, the buffer contains the output and no queue timer is left pending; (b) after an output, no eat timer for that buffer expires in the following seconds; (c) the same with the buffer not shown; (d) an output split into chunks leaves the same content as a whole one; (e) the global values of the three options and those of an unrelated eat terminal do not change. The existing tests stay green.

## 2. Integrated verification

- [x] 2.1 Run the full `make test`, `make lint` and `make compile`. Verify that there are no new failures.
- [x] 2.2 Measure the CPU of PGTK Emacs with the change's code, not with the options set by hand, in the proposal's reproduction, with the session visible and hidden. Verify that it stays below 60 % of the value without the change in both cases.
- [x] 2.3 Manual test in the user's Emacs with relaunched sessions: verify that CPU goes down with the spinner active and that there is no annoying flicker in long responses or when resuming a long conversation.
