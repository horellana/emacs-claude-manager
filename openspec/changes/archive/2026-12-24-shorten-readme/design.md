# Design

## Context

The README is the only documentation. Other branches in progress (Emacs 30, mode line) also have to document their part, so this change is merged first and they add to the new structure.

## Goals / Non-Goals

**Goals:** someone new decides and installs from the README alone; whoever already uses the package finds the reference in one hop.

**Non-Goals:** rewriting the reference, or documenting anything the code does not do yet.

## Decisions

1. **Move the text, not rewrite it.** Only links, heading levels and references such as "see above" change. A rewrite would hide losses in the review.
2. **One document per reader's task:** `docs/usage.md`, `docs/remote-sessions.md`, `docs/how-it-works.md` (with the channel security), `docs/upgrading.md` and `docs/development.md` (tests, benchmarks, CI, manual test).
   - Rejected: a single `docs/manual.md`, which only moves the problem to another file.
   - Rejected: deleting the upgrade notes. No version was released, but whoever installed from the repository may need them.
3. **The comparison states only what was checked in the documentation of each alternative, with a link and the date.** It says also when the other is the better choice. An unverifiable claim is left out.

## Risks / Trade-offs

- [Content lost while moving] → Compare every line of the old README with the new set of documents.
- [Broken links] → Check every relative link and anchor.
- [The comparison goes stale] → It carries a date and is limited to differences of approach.
