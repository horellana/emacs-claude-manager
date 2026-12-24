# Design

## Decisions

1. **Text in the buffer, inserted after `tabulated-list-print` when there are no entries.** Each redraw erases the buffer, so it disappears by itself. It carries no `tabulated-list-id`, so row commands see no session there. Rejected: an entry of the list, which every command would have to exclude.
2. **The keys come from `substitute-command-keys` with the panel's map**, so they follow what the user bound.
3. **Dimmed face `shadow`**, like the other secondary texts. Text: `No sessions yet. Press c to create one or ? to see all the commands.`

## Risks / Trade-offs

- [Point jumps on each refresh] → With the hint shown, a redraw keeps point where it was, within the buffer.
