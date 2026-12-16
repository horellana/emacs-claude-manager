# Proposal

## Why

Claude Code ya puede pasar una conversación a una **sesión en segundo plano** (`claude --bg`, `claude agents`, `claude attach`, `claude stop`). Esa sesión la ejecuta un proceso `claude bg-spare …` del daemon de Claude Code, cuya línea de órdenes no lleva `--resume <id>` ni `--session-id <id>`. Por eso la comprobación actual no la ve: al retomar desde el panel se lanza `claude --resume <id>`, que termina con código 1 y el mensaje "That session is running in the background (51fa75a2)…". El usuario se queda con una terminal muerta y sin explicación en Emacs. Pasó el 2026-12-15 con una sesión remota en `mac:synapse-platform`.

## What Changes

- Antes de retomar una sesión MUERTA, local o remota, se consulta `claude agents --json` en la máquina donde corre la sesión. Si hay una sesión en segundo plano (`kind: "background"`) con el mismo `sessionId`, la conversación sigue activa.
- En ese caso se pregunta al usuario si quiere detener la sesión en segundo plano y retomarla aquí. La pregunta nombra su id corto.
  - Si responde que no, sale un `user-error` que dice que la conversación sigue en segundo plano y cómo abrirla (`claude attach <id>`), y no se lanza nada.
  - Si responde que sí, se ejecuta `claude stop <id>`, se espera a que la sesión deje de aparecer en la lista y entonces se lanza `--resume`. Si no se detiene a tiempo, sale un `user-error` y no se lanza nada.
- En remoto, la consulta va en el mismo `ssh` del preflight que ya existe, sin añadir conexiones. La parada usa un segundo `ssh` síncrono con tope, igual que la del proceso huérfano.
- Si el `claude` instalado no tiene `agents` o la consulta falla, se conserva el comportamiento actual.
- Una opción nueva, `claude-manager-resume-stop-running`, decide qué hacer al retomar cuando la conversación sigue en marcha, tanto en una sesión en segundo plano (local o remota) como en un proceso huérfano remoto: `ask` (por defecto) pregunta, `t` la detiene sin preguntar y `nil` nunca la detiene (mismo mensaje que al rechazar la pregunta, sin lanzar nada).

## Capabilities

### New Capabilities

Ninguna.

### Modified Capabilities

- `remote-sessions`: una sesión en segundo plano de Claude Code en el host también cuenta como conversación viva y se ofrece detenerla antes de retomar. Además, "Retomar una sesión remota" (el proceso huérfano) pasa a depender de la opción `claude-manager-resume-stop-running`.
- `session-panel`: al retomar en local se aplica la misma regla: no se lanza `--resume` mientras la conversación siga en una sesión en segundo plano sin antes ofrecer detenerla. Se añade la opción `claude-manager-resume-stop-running`.

## Impact

- `claude-manager-remote.el`: el script del preflight lista las sesiones en segundo plano; el plist del preflight gana `:background`.
- `claude-manager-core.el`: `claude-manager-resume` y `claude-manager-core--resume-remote` preguntan y detienen la sesión antes de lanzar. Hay una consulta local nueva, síncrona y con tope.
- `claude-manager-core.el` define la opción `claude-manager-resume-stop-running` y la aplica a la sesión en segundo plano y al huérfano remoto. `README.md` la documenta.
- Dependencia externa: los subcomandos `claude agents --json` y `claude stop <id>` de Claude Code, que son una interfaz interna y pueden cambiar. Se leen como mejor esfuerzo.
- Tests: preflight remoto (stub de `claude`), core local y remoto, y el script de parada.
