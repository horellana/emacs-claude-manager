# Design

## Context

- `test/bin/ssh-stub` (`#!/bin/sh`) assembles a block `CALL pid`, one base64 line for each argument and `END`, and appends it with `printf '%s\n' "$block" >> "$log"`. On exit it appends `EXIT pid code`.
- `claude-manager-remote-test-calls` reads the whole file, splits it into lines and calls `base64-decode-string` on each line of an open block. A truncated or mixed line signals an error, and the test fails with "Invalid base64 data".
- Measured with `strace`, for a 30 KB block:
  - bash does a `write` of 7 bytes, then chunks of 4096 bytes and a final one of 4;
  - dash does a `write` of the block and another of `\n`.

  Neither of the two writes the record in one go.

## Goals / Non-Goals

**Goals:**
- That no reader can see half a record, nor two writers mix records, with dash or with bash as `/bin/sh`.
- That the API of the helpers (`claude-manager-remote-test-calls`, `-launch-calls` and `-preflight-calls`) still returns the same: plists `(:pid :argv :exit)` in call order.

**Non-Goals:**
- Changing the package code.
- Retrying flaky tests. The cause is fixed.

## Decisions

### D1. One file per record, with atomic writing

`SSH_STUB_LOG` now names a **directory**. Each record is written to `"$log/.tmp.$$.<n>"` and then renamed with `mv` to `"$log/<ns>-<pid>-call"` or `"$log/<ns>-<pid>-exit"`, where `<ns>` is `date +%s%N`. Renaming within the same file system is atomic. The temporary files start with a dot and the reader ignores them.

- Alternative rejected: making the reader tolerant, ignoring the last incomplete line or a block that does not decode. It does not fix the interleaving between two writers, which corrupts the log forever.
- Alternative rejected: `flock` around the append. It protects the writers from each other, but the Emacs reader does not take the lock and can still see half a record.

### D2. Order and pairing

- The calls are sorted by file name: first `<ns>` and, on a tie, the pid.
- `EXIT` is paired by pid, as today, so their relative order does not matter.
- The internal format of the call file does not change (`CALL`, base64 lines, `END`). The parser reuses its current logic file by file.

### D3. Other uses of the log

- The variable `claude-manager-remote-test-log` points to the directory, and the helper creates it before launching stubs.
- The preflight still recognizes the stub processes by `SSH_STUB_LOG=<path>` in their environment. The path changes but is still unique per test.
- The test that checks that the password does not appear in any file goes over the files of the directory. If it did not, `file-regular-p` on a directory would silently leave the check empty.

## Risks / Trade-offs

- [`date +%s%N` is GNU.] → The stub only runs on Linux, both in Guix and in CI. If `%N` is not expanded, the order by pid is still stable within a single test, but it is documented in the stub's header.
- [A stress test is probabilistic.] → It uses many concurrent calls with arguments of more than 8 KiB, so that with bash the mixing is almost certain before the fix. The writer must show that it fails locally in a repeatable way, for example 3 of 3 runs.
