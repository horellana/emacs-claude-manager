# Tasks

## 1. Protocolo y validación (funciones puras)

- [x] 1.1 Añadir la decodificación de una línea del canal: tope de 16 KiB, `json-parse-string` en `condition-case`, sobre estricto por operación (`v` = 1, `op` ∈ {event, password}, claves exactas) y, para `event`, UUID en `emacs_id` y `session_id`, `hook_event_name` en la lista registrada, opcionales como cadenas de 4096 caracteres como máximo y claves extra ignoradas; devuelve el mismo plist de evento que hoy o nil (D2, D3). Se verifica con tests unitarios de los escenarios de event-channel "Versión desconocida", "Campo desconocido en el sobre", "JSON inválido o con anidamiento extremo", "Campo extra dentro del evento", "Identificador de conversación inválido" y "Nombre de evento desconocido", y de que una forma Lisp en un campo de texto se devuelve como texto sin evaluarse.

## 2. Listener local

- [x] 2.1 Añadir el módulo del listener: directorio privado (crear 0700 o exigir dueño y modo), socket aleatorio 0600, apertura perezosa, cierre y borrado en `kill-emacs-hook`, limpieza de sockets que rechazan la conexión (D6). Se verifica con tests en batch con un socket real de los escenarios "Directorio ajeno", "Dos instancias de Emacs" (dos listeners en el mismo directorio), "Restos de un Emacs que terminó mal" y "Salir de Emacs", y comprobando los modos de directorio y socket.
- [x] 2.2 Recepción por conexión: acumular, cortar en `\n`, una petición por conexión, plazo de 5 s, tope de 32 conexiones, cierre silencioso de lo inválido y aplicación diferida del evento con timer (D1, D4). Se verifica con tests con socket real y reloj falso de "Un mensaje con código Lisp" (`(kill-emacs)` no se evalúa), "Línea demasiado larga", "Mensaje fragmentado", "Evento válido", "Evento de una sesión desconocida", "Conexión que no termina su línea" y "Muchas conexiones a la vez".
- [x] 2.3 Operación `password`: responder `{"password":…}` o `{"password":null}` y olvidar el nonce al leerlo (D5). Se verifica con tests de "Primera petición de un nonce" y "Segunda petición del mismo nonce", y de nonce caducado.

## 3. Script de hook y dependencias

- [x] 3.1 Reescribir `bin/claude-manager-hook` con un solo modo (`EMACS-ID SOCKET JQ TIMEOUT NC`): mensaje con `jq -c`, envío desacoplado con `timeout 60 nc -U`, salida siempre 0 (D7). Se verifica con los tests del script contra un listener real: el evento llega, y con programas ausentes, socket inexistente o Emacs ocupado el script termina al instante con 0 y sin salida.
- [x] 3.2 Resolver `nc` local y comprobar `-U` en la verificación de dependencias de crear y retomar, dejar de exigir `emacsclient` y `base64`, y generar el `--settings` con la ruta del socket propio (D8). Se verifica con tests de los escenarios de session-panel "Retomar sin dependencias", "nc local sin soporte de sockets Unix" y "Sin emacsclient" (el servidor de Emacs sigue sin arrancar), y de "Una sesión no recibe la dirección del servidor de Emacs".

## 4. Sesiones remotas

- [x] 4.1 Reenviar con `ssh -R` el socket propio, pedir la contraseña con el mensaje `password` y leerla con `jq -r`, y quitar `base64` del preflight remoto (D5, D7). Se verifica con los tests del stub ssh y de remote-core: eventos remotos llegan ("Claude termina su turno en el remoto", "Dos sesiones en el mismo host", "Canal de una ejecución anterior"), el llavero se desbloquea con la contraseña una sola vez, y "Un proceso del host intenta ejecutar código en Emacs" (protocolo de `server.el` por el canal reenviado: nada se evalúa).

## 5. Corte limpio y documentación

- [x] 5.1 Eliminar `claude-manager-hook-receive`, `claude-manager-remote-password`, `claude-manager-ensure-server`, `claude-manager-hooks-socket` y los modos `emacsclient` y `--nc` del script, y adaptar los tests y helpers que los usaban (D9). Se verifica con `grep` sin resultados en el código y con `nice -n 20 make test`, `nice -n 20 make compile lint` en verde.
- [x] 5.2 Actualizar el README: sección de seguridad (el canal no evalúa nada; riesgo restante: eventos falsos de un proceso del mismo usuario), dependencias (`nc` con `-U`, sin `emacsclient`), "Cómo funciona", la dependencia de `server.el` retirada de las limitaciones y la nota de retomar sesiones vivas tras actualizar. Se verifica revisando el diff.

## 6. Verificación integrada

- [x] 6.1 Prueba manual en un Emacs aparte, con registry propio y `netcat-openbsd` disponible, de una sesión local y una remota en `mac`: los estados se actualizan, el llavero se desbloquea, `server-running-p` sigue en nil, y enviar `(kill-emacs)` o una línea del protocolo de `server.el` al socket local y al reenviado no tiene efecto. Se verifica anotando el resultado en esta tarea.
  - Resultado (2026-12-21, Emacs aislado en tmux con registry y `XDG_RUNTIME_DIR` propios): el canal se abre con la primera sesión (socket 0600 en directorio 0700). La sesión local pasó a TRABAJANDO (herramienta `Bash`) y a TERMINÓ, y la remota en `mac` hizo lo mismo, con eventos llegados por el canal. `ssh -R` reenvía el socket del canal. `server-running-p` y `server-process` siguieron en nil. `(kill-emacs)`, `(setq …)`, líneas del protocolo de `server.el` y un evento válido con Lisp en `reason`, enviados al socket local y al reenviado desde el Mac, no se evaluaron y Emacs siguió respondiendo; un nonce desconocido recibió `{"password":null}`. El hash de `~/.claude/settings.json` no cambió. El desbloqueo del llavero no se ejerció: el llavero del Mac ya estaba abierto y no se bloqueó para no afectar otra sesión remota viva; queda cubierto por los tests automáticos con el stub.

## Workflow follow-up

- Añadir `netcat-openbsd` al paquete Guix del usuario antes de actualizarlo.
- Archivar el change tras la revisión y sincronizar las specs.
