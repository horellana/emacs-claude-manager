# Proposal

## Why

Claude Code ya puede pasar una conversación a una **sesión en segundo plano** (`claude --bg`, `claude agents`, `claude attach`, `claude stop`). Esa sesión la ejecuta un proceso `claude bg-spare …` del daemon de Claude Code, cuya línea de órdenes no lleva `--resume <id>` ni `--session-id <id>`. Por eso la comprobación actual no la ve: al retomar desde el panel se lanza `claude --resume <id>`, que termina con código 1 y el mensaje "That session is running in the background (51fa75a2)…". El usuario se queda con una terminal muerta y sin explicación en Emacs. Pasó el 2026-12-15 con una sesión remota en `mac:synapse-platform`.

Además, la prueba manual del 2026-12-23 (Claude Code 2.1.357) mostró que `/background` no conserva el id: crea una conversación nueva, la **copia**, con otro `sessionId`. Buscar solo el id que guarda el panel no la encuentra, y al retomar se reabre la conversación antigua, sin lo hecho en segundo plano, mientras la copia sigue viva.

## What Changes

- Al retomar se sigue la continuación de la conversación: si el transcript termina con una entrada `continued-in`, la conversación que cuenta es la copia a la que apunta. Se busca en segundo plano y se retoma esa, y el panel guarda su id. Si la copia no tiene ningún turno, se retoma la anterior, porque Claude Code no puede retomar una conversación vacía.

- Antes de retomar una sesión MUERTA, local o remota, se consulta `claude agents --json` en la máquina donde corre la sesión. Si hay una sesión en segundo plano (`kind: "background"`) con el `sessionId` de la conversación o de su continuación, la conversación sigue activa.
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
- `claude-manager-naming.el` o `claude-manager-core.el`: lectura local de la continuación. En remoto la hacen el script del preflight y el de parada, sin conexiones nuevas.
- Formato interno: la entrada `continued-in` del transcript se lee como mejor esfuerzo, igual que `ai-title`. Si falta o no se entiende, se usa el id guardado, como hasta ahora.
- Tests: preflight remoto (stub de `claude`), core local y remoto, y el script de parada.
