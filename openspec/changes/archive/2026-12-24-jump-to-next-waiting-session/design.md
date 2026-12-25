# Design

## Decisions

1. **It visits the sessions that the indicator counts, in the order of the panel**: PERMISSION and CONFIRM first, then DONE, by `claude-manager-session-attention-state` and `claude-manager-panel-sort`.
2. **It remembers which ones it has already visited**, as the id and the time of the last change of state, and goes to the first one not visited. When all are, it forgets them and starts again. Rejected: "the one after the current buffer", because visiting a DONE session takes it out of the list, and the next call would go back to the first PERMISSION one without ever reaching the rest.
   - A session that changes state counts as not visited.
   - The session of the current buffer, or of the row at point in the panel, is skipped if there is any other.
   - In the panel, if the only one is the row at point and it has a terminal, it is visited: the user is not in it yet.
3. **It shows the terminal in the selected window**, as `RET` does in the panel.
4. **A session in CONFIRM has no terminal to answer in**: it opens the panel with point on its row, where `R` answers. The same goes for any other session without a live buffer.
5. **With nothing pending it says so in the echo area** and does not move. If the only one is the current one (its terminal, or its row in the panel when it has no terminal), it says that no other session needs the user.
6. **No global key is set.** The documentation shows how to bind it. `a` in the panel, for "attention", the key Magnus uses for the same.
7. **It is autoloaded and starts the package**, like `claude-manager`.
