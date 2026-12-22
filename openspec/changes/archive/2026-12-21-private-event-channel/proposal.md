# Proposal

## Why

Hoy los eventos de los hooks llegan a Emacs por el socket de `server.el`, que evalúa cualquier Lisp que reciba. En las sesiones remotas `ssh -R` reenvía ese socket al host, así que cualquier proceso del usuario allí, incluido el propio agente (que ve la ruta del socket en su `--settings`), puede ejecutar código arbitrario en el Emacs local. Lo mismo vale en local para cada `claude`. Además, el canal remoto depende del protocolo interno de `server.el`.

## What Changes

- Emacs abre su propio canal de eventos: un socket Unix servido con `make-network-process` que solo entiende mensajes JSON de una línea y **nunca evalúa** lo que recibe.
- Protocolo versionado con dos operaciones: `event` (sin respuesta) y `password` (responde una vez por nonce con la contraseña del llavero remoto). Validación positiva: sobre estricto (clave desconocida = mensaje descartado), claves extra dentro de `event` ignoradas, identificadores con formato UUID o hexadecimal, `hook_event_name` de una lista conocida, largo máximo por línea.
- Límites del canal: una petición por conexión, plazo para recibir la línea, tope de conexiones abiertas; lo inválido se cierra en silencio. El filtro solo encola; el trabajo se difiere con timers.
- Ciclo de vida del socket local: directorio privado (0700, dueño verificado), socket 0600, nombre aleatorio por instancia de Emacs, arranque perezoso, cierre al salir de Emacs y limpieza de sockets abandonados.
- Las sesiones locales y remotas usan el mismo canal; `ssh -R` reenvía el socket propio en vez del de `server.el`.
- El script de hook envía siempre con `nc -U`; `nc` con soporte de sockets Unix pasa a ser obligatorio también en local y se comprueba antes de lanzar o retomar.
- **BREAKING**: se elimina el camino por `server.el`: `claude-manager-hook-receive`, `claude-manager-remote-password`, `claude-manager-ensure-server` (el paquete ya no arranca el servidor de Emacs) y el modo `emacsclient` del script. `emacsclient` deja de ser dependencia. Sin versión de transición: una sesión que siga viva mientras se recarga el paquete deja de actualizar su estado hasta retomarla.
- El `session_id` de un evento se valida como UUID antes de guardarlo, para que un evento falso no cambie la conversación que retoma `R`.

## Capabilities

### New Capabilities
- `event-channel`: canal privado por el que las sesiones envían eventos y piden datos a Emacs: protocolo, validación, garantía de no evaluar, límites, respuesta de contraseña y ciclo de vida del socket.

### Modified Capabilities
- `session-panel`: "Dependencias verificadas antes de lanzar" pasa a exigir `nc` con sockets Unix en lugar de `emacsclient`.
- `remote-sessions`: "Eventos de sesiones remotas" deja de exponer el servidor de Emacs en el host: lo reenviado solo acepta el protocolo del canal propio.

## Impact

- Código: `claude-manager-events.el` (recepción y validación), `claude-manager-hooks.el` (socket, dependencias, `--settings`), `claude-manager-core.el` (lanzamiento local y remoto, contraseña, eliminación de `ensure-server`), `claude-manager-remote.el` (contraseña), `bin/claude-manager-hook` (un solo modo con `nc -U` y JSON), y un módulo nuevo para el listener.
- Tests: los del script de hook, del pipeline, de sesiones remotas y del stub ssh que hoy hablan el protocolo de `server.el`.
- Dependencias: `nc` con `-U` (p. ej. `netcat-openbsd`) en local; el paquete Guix del usuario debe incluirlo. `emacsclient` deja de usarse.
- Documentación: sección de seguridad, dependencias y "Cómo funciona" del README.
