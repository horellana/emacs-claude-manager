# Proposal

## Why

Opening the event channel is meant to delete the sockets abandoned by an Emacs that ended badly. The sweep recognizes them by the English text of the system error ("Connection refused"), which Emacs translates to the user's language. With `LC_ALL=es_ES.utf8` the text is "Conexión rehusada", so nothing is ever deleted and dead sockets pile up. It was reproduced on 2026-12-24.

## What Changes

- Abandoned sockets are deleted whatever the language of the system messages.
- A socket is still kept on any outcome other than a refused connection.

## Capabilities

### New Capabilities

None.

### Modified Capabilities

- `event-channel`: the cleanup of abandoned sockets does not depend on the language of the system.

## Impact

- `claude-manager-channel.el`: the probe of the sweep.
