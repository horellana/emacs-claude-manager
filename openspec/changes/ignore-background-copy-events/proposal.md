# Proposal

## Why

`/fork` y `/background` crean una copia de la conversación que corre en segundo plano y hereda los hooks de `--settings`, con el identificador de la misma fila del panel. Sus eventos llegan como si fueran de la sesión: cambian el `claude-session-id` y el título de la fila, y pueden cambiar su estado, aunque el usuario siga en la conversación original. Si esa sesión muere, `R` abre la bifurcación y no la original. Se vio en `mac` el 2026-12-23 con Claude Code 2.1.357.

## What Changes

- El hook no envía nada cuando corre en una sesión en segundo plano de Claude Code, que se reconoce por la variable de entorno `CLAUDE_JOB_DIR`.
- Las sesiones lanzadas desde Emacs arrancan sin esa variable, para que un Emacs abierto desde una sesión en segundo plano no se quede sin eventos.
- Los cambios de conversación en primer plano (`/clear`, `/resume`, `/branch`) siguen actualizando la fila como hasta ahora.

## Capabilities

### New Capabilities

Ninguna.

### Modified Capabilities

- `session-panel`: los eventos de una copia en segundo plano no afectan a la fila de la sesión de la que salió, sea local o remota.

## Impact

- `bin/claude-manager-hook`: una comprobación al inicio. El mismo script se usa en local y en remoto.
- `claude-manager-host-eat.el`: el entorno del proceso de la terminal.
- `README.md`: qué se ve en el panel tras `/fork` y `/background`.
- Las sesiones que ya estén abiertas al actualizar conservan el hook con el que se lanzaron hasta que se retomen.
