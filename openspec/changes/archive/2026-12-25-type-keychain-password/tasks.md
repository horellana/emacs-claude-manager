## 1. Tests

- [x] 1.1 Make the fake `ssh` and `security` ask on the terminal like macOS does
- [x] 1.2 Write the failing tests of the backend operation: prompt whole and split, once, expiry, end of the process, no echo kept
- [x] 1.3 Write the failing tests of the launch: unlock, refusal, no prompt, repeated prompt, password nowhere, control characters
- [x] 1.4 Replace the tests of the `password` operation by its rejection
- [x] 1.5 Write the optional test against a real Mac with a throwaway keychain

## 2. Implementation

- [x] 2.1 Add `claude-manager-host-answer-prompt` to the contract and to the eat backend
- [x] 2.2 Ask for the password on the terminal in the launch script and arm the answer in the launch
- [x] 2.3 Refuse passwords with control characters
- [x] 2.4 Remove the `password` operation, the nonce table and its timer

## 3. Documentation and checks

- [x] 3.1 Update how-it-works, remote-sessions, development and upgrading
- [x] 3.2 Pass the full suite, compile and lint
- [x] 3.3 Pass the optional test against a real Mac and check that its keychains did not change
