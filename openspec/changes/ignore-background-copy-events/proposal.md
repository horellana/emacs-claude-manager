# Proposal

## Why

`/fork` crea una copia de la conversación que corre en segundo plano y hereda los hooks de `--settings`, con el identificador de la misma fila del panel. Sus eventos llegan como si fueran de la sesión: cambian el `claude-session-id` y el título de la fila, y pueden cambiar su estado, aunque el usuario siga en la conversación original. Si esa sesión muere, `R` abre la bifurcación y no la original. Se vio en `mac` el 2026-12-23 con Claude Code 2.1.357.

## What Changes

- El hook no envía nada cuando corre en una bifurcación. La reconoce por la carpeta de la sesión en segundo plano (`CLAUDE_JOB_DIR`), cuyo `state.json` nombra la conversación de la que se bifurcó.
- Las demás sesiones en segundo plano siguen informando a la fila. Hace falta porque la tecla `←` (vista de agentes) pasa la propia sesión a segundo plano, y al volver se sigue trabajando en ella en la misma terminal.
- Las sesiones lanzadas desde Emacs arrancan sin esa variable, para que un Emacs abierto desde una bifurcación no se quede sin eventos.
- Los cambios de conversación en primer plano (`/clear`, `/resume`, `/branch`) siguen actualizando la fila como hasta ahora.

## Capabilities

### New Capabilities

Ninguna.

### Modified Capabilities

- `session-panel`: los eventos de una bifurcación no afectan a la fila de la sesión de la que salió, sea local o remota.

## Impact

- `bin/claude-manager-hook`: una comprobación al inicio. El mismo script se usa en local y en remoto.
- `claude-manager-host-eat.el`: el entorno del proceso de la terminal.
- `README.md`: qué se ve en el panel tras `/fork`.
- Las sesiones remotas abiertas al actualizar conservan el hook con el que se lanzaron hasta que se retomen desde un Emacs reiniciado.
