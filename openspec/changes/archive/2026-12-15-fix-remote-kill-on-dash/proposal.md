# Proposal

## Why

Al retomar una sesión remota cuya conversación sigue viva en el host, `claude-manager-core--end-orphan` termina el grupo del proceso huérfano con `kill -TERM -- -PGID` y comprueba que terminó con `kill -0 -- -PGID`, ejecutados con `/bin/sh`. En Debian y Ubuntu `/bin/sh` es dash, y su `kill` rechaza `--` antes de un PID negativo ("Illegal number"). Las dos órdenes fallan, el script sale con 0 y el sistema informa que terminó el proceso. Así se lanza un segundo `claude` sobre la misma conversación, que es justo lo que el requisito "Retomar una sesión remota" de `remote-sessions` prohíbe.

El primer run de CI (PR #19, runner Ubuntu) lo detectó: T100 y T101 de `test/claude-manager-remote-core-test.el` fallan. En local no aparece porque en Guix `/bin/sh` es bash, y en macOS `/bin/sh` tampoco es dash.

## What Changes

- `claude-manager-core--end-orphan` usa `kill -TERM -PGID` y `kill -0 -PGID`, sin `--`. Esa forma funciona en dash y en bash (lo comprobé con ambos), y es la que ya usa el vigilante del lanzamiento remoto (`kill -HUP -$g`, `kill -KILL -$g`).
- El script se genera en una función pura, para poder probarlo con dash y con bash sin depender del `/bin/sh` de la máquina.
- `manifest.scm` añade `dash`, para que la prueba corra también en local.

## Capabilities

### New Capabilities

Ninguna.

### Modified Capabilities

Ninguna. El requisito "Retomar una sesión remota" ya exige este comportamiento; el cambio corrige la implementación para que lo cumpla en hosts con dash. Se declara `skip_specs: true`.

## Impact

- `claude-manager-core.el`: `claude-manager-core--end-orphan` y una función nueva que devuelve el script.
- Tests nuevos en `test/claude-manager-remote-core-test.el` (o un archivo nuevo de tests del script).
- `manifest.scm`: `dash`.
- Desbloquea el PR #19 (`add-github-ci`), cuyo job `test (31.1)` falla en T100 y T101 por este bug.
