# Design

## Context

`claude-manager-channel--probe` connects without waiting and compares the error text with "Connection refused". Emacs gives no error number for a failed connection, only the text of `strerror`, translated according to `system-messages-locale`.

Measured on Emacs 31.1 with `LC_ALL=es_ES.utf8`: the error of a local socket is already stored when `make-network-process` returns. Binding `system-messages-locale` to `"C"` around that call gives the English text; binding it only when reading the status does not.

## Goals / Non-Goals

**Goals:** recognize a refusal in any language, without blocking.

**Non-Goals:** changing when the sweep runs or which files it considers.

## Decisions

1. **Bind `system-messages-locale` to `"C"` around the `make-network-process` of the probe.** The comparison stays as it is. The binding is dynamic, so the user's setting is untouched afterwards.
   - Rejected: a list of translations, which is incomplete by nature.
   - Rejected: treating any failure as a refusal, because a full backlog (EAGAIN) belongs to a live Emacs.
   - Rejected: reading `/proc/net/unix`, which only exists on Linux.

## Risks / Trade-offs

- [A system could word the refusal differently in the C locale] → The file is kept, as today: it fails on the safe side.
- [The Spanish locale may be missing where the tests run] → The test must not pass silently there: it is skipped with a reason, or the translation is simulated so that it always runs.
