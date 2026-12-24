# Proposal

## Why

En la terminal de una fila, la tecla `←` abre la vista de agentes, y un mensaje escrito ahí lanza un agente nuevo con su propia conversación. Ese agente hereda los hooks de la fila, así que sus eventos llegan como si fueran de la sesión y cambian la conversación guardada. Si la sesión muere, `R` puede abrir la del agente. Se vio en local el 2026-12-23. Es el mismo problema que el de `/fork`, resuelto en `ignore-background-copy-events`, por otro camino.

## What Changes

- El hook tampoco envía nada cuando corre en un agente lanzado desde la vista de agentes. Lo reconoce por dos datos del `state.json` de su carpeta, y solo si coinciden los dos.
- La sesión de la fila sigue informando después de volver de la vista de agentes, y las copias de `/background` también.

## Capabilities

### New Capabilities

Ninguna.

### Modified Capabilities

- `session-panel`: los eventos de un agente lanzado desde la vista de agentes no afectan a la fila en cuya terminal se lanzó, sea local o remota.

## Impact

- `bin/claude-manager-hook`: la comprobación de bifurcaciones se amplía. El mismo script se usa en local y en remoto.
- `README.md`: se quita la limitación sobre estos agentes y se explica qué pasa si se abre uno en la terminal de la fila.
- Las sesiones remotas abiertas al actualizar conservan el hook anterior hasta reiniciar Emacs y retomarlas.
