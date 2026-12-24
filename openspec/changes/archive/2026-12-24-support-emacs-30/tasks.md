# Tasks

## 1. Emacs 30.1

- [x] 1.1 Compile and run the suite on Emacs 30. Verified on 30.2 (Guix 1.5.0): `make compile` without warnings; `make test`, 1304 tests, 0 unexpected, 2 allowed skips.
- [x] 1.2 Lower `Package-Requires` to 30.1 and state it in `README.md` and `docs/development.md`. Verify that no other place declares 31.1 as the minimum.
- [x] 1.3 Add 30.1 to the matrix of `ci.yml` and limit the linter to 31.1.
- [x] 1.4 Verify in the PR that `test (30.1)` and `test (31.1)` run the suite and end in green. Result (PR #95): 1304 tests on each, 0 unexpected, 3 allowed skips.
