# Design

## Context

Ver proposal.md (Why). Hoy hay tres usos del servidor de Emacs:

- Hook local: `emacsclient --no-wait --eval "(claude-manager-hook-receive ID B64)"`, desacoplado y con `timeout 60`.
- Hook remoto (`--nc`): el mismo `-eval` escrito a mano en el protocolo de `server.el` por `nc -U` sobre el socket que `ssh -R` reenvía a `~/.cache/claude-manager/<id>-<nonce>.sock`.
- Contraseña del llavero: el script de lanzamiento remoto envía `-eval (claude-manager-remote-password "NONCE")` y lee la respuesta `-print` con `sed`.

`claude-manager-ensure-server` arranca `server-start` si hace falta. El registry no guarda ni el socket ni el `--settings`: ambos se generan en cada lanzamiento o retoma. `json-parse-string` de Emacs 31.1 rechaza con `json-object-too-deep` a partir de unos 10000 niveles (medido) y no crea símbolos.

## Goals / Non-Goals

**Goals:**
- Ningún proceso que pueda conectarse al canal, local o remoto, puede ejecutar código en Emacs.
- Un único camino para eventos y contraseña, sin `server.el` ni `emacsclient`.
- Validación positiva en el borde; impacto de un mensaje falso acotado a estados del panel.

**Non-Goals:**
- Autenticar al emisor dentro del usuario: un proceso del mismo usuario (incluido el agente) puede seguir enviando eventos falsos de una sesión conocida. Un token por sesión no ayuda porque el agente lo leería del mismo `--settings`.
- Cambiar el transporte remoto (`ssh -R`) o el directorio remoto de sockets.
- Compatibilidad con sesiones lanzadas por una versión anterior del paquete.

## Decisions

### D1. Listener propio con `make-network-process`
Un servidor `:family 'local :server t` con `:filter` y `:sentinel`; cada conexión acumula en un buffer de texto propio (o una cadena en la propiedad del proceso). El filtro solo acumula, comprueba el tope de 16 KiB y, al ver `\n`, encola la línea con un timer de 0 s y cierra (o responde y cierra en `password`).
Alternativas: seguir con `server.el` restringiendo funciones (imposible: `server.el` evalúa siempre); TCP en localhost con token (accesible a todos los usuarios de la máquina, exige bash `/dev/tcp`).

### D2. JSON de una línea, sin capa intermedia
`{"v":1,"op":"event","emacs_id":"<uuid>","event":{...}}` y `{"v":1,"op":"password","nonce":"<8hex>"}`; respuesta de `password`: `{"password":"..."}` o `{"password":null}`. El script lo construye con `jq -c` (una línea, escapes resueltos) y lee la respuesta con `jq -r`.
Alternativas: sexps (`read` interna símbolos, admite `#1=`, invita a `eval`, difícil de escribir en `sh`); línea ad-hoc con JSON en base64 (validable con una regex, pero dos formatos; el base64 solo existía para el `-eval` de `server.el`).

### D3. Validación en capas
1. Tope de 16 KiB (16384 bytes UTF-8, contando el `\n` final) antes de parsear y una sola línea por conexión.
2. `json-parse-string` (`:object-type 'hash-table`, `:null-object nil`, `:false-object :false`) dentro de `condition-case`. Con tablas hash las claves quedan como cadenas: con `'alist` Emacs 31.1 interna cada clave (medido), y un emisor podría hacer crecer el obarray con claves inventadas.
3. Sobre estricto: objeto; conjunto de claves exacto por operación; `v` = 1 (entero); `op` ∈ {event, password}.
4. `event`: `emacs_id` y `session_id` con regex UUID anclada; `hook_event_name` ∈ lista de eventos registrados en `claude-manager-hooks`; opcionales (`notification_type`, `reason`, `transcript_path`, `tool_name`, `agent_id`) cadenas de 4096 caracteres como máximo, de lo contrario se descarta el evento; claves extra ignoradas.
5. El resultado es el mismo plist que hoy produce `claude-manager-events--parse`, de modo que `claude-manager-events-apply` y lo que sigue no cambian.
Errores: siempre silencio y cierre; nunca `display-warning` por entrada externa (evita que un emisor llene `*Warnings*`).

### D4. Límites
Plazo de 5 s por conexión (timer por conexión, cancelado al cerrar), tope de 32 conexiones abiertas (la 33.ª se cierra en el acto), una petición por conexión. Valores en constantes internas, no `defcustom`.

### D5. Contraseña de un solo uso
Se mantiene la tabla nonce → contraseña con caducidad; la lectura borra la entrada. El orden de lanzamiento no cambia: el script remoto pide la contraseña y desbloquea el llavero antes de ejecutar `claude`, de modo que el nonce visible en `ps` ya está consumido cuando arranca el agente.

### D6. Socket local
Directorio `$XDG_RUNTIME_DIR/claude-manager/` o, sin esa variable, `/tmp/claude-manager-<uid>/`. Se crea con modo 0700; si existe, se exige dueño = uid de Emacs y modo sin bits de grupo ni otros, o se niega a lanzar nombrando el directorio. Socket `<16 hex aleatorios>.sock`, `set-file-modes` 0600 tras crearlo. Se abre perezosamente desde la verificación de dependencias de crear/retomar y se cierra (y se borra) en `kill-emacs-hook`. En cada crear/retomar se comprueba que el listener sigue vivo y el archivo del socket existe (p. ej. `/run/user/UID` borrado al cerrar sesión con un Emacs daemon vivo); si no, se cierra lo que quede y se abre un socket nuevo. Al abrirlo se borran los `*.sock` del directorio que rechazan la conexión (un intento de conexión no bloqueante por socket, con `:nowait`).

### D7. Script de hook con un solo modo
`claude-manager-hook EMACS-ID SOCKET JQ TIMEOUT NC`: valida el UUID, construye el mensaje con `jq -c --arg id` y lo envía con `timeout 60 nc -U` desacoplado (stdio a `/dev/null`, en segundo plano), saliendo siempre con 0. `base64` y `emacsclient` dejan de ser dependencias, en local y en el remoto: el script de lanzamiento remoto lee la contraseña con `jq -r` en vez de `sed` + `base64 -d`, y el preflight remoto deja de exigir `base64`.

### D8. Dependencias locales
La resolución de programas locales sustituye `emacsclient` y `base64` por `nc` y comprueba `-U` con la misma prueba que el preflight remoto (`nc -h` muestra `-U`). Ruta absoluta pasada al script, sin búsqueda en PATH. La prueba de `-U` es la única espera síncrona del paquete: se ejecuta una sola vez por binario de `nc` (ruta y fecha de modificación) con un tope de 5 s y su resultado se guarda; la función queda en la lista permitida de la prueba de no bloqueo con su motivo. Alternativas: prueba asíncrona dentro de una operación (cambia el flujo y el momento de los errores de crear en local); prueba al cargar (el primer crear tras arrancar podría negarse).

### D9. Corte limpio
Se eliminan `claude-manager-hook-receive`, `claude-manager-remote-password`, `claude-manager-ensure-server`, `claude-manager-hooks-socket` y los modos `emacsclient`/`--nc` del script. Sin alias obsoletos.

## Risks / Trade-offs

- [El agente falsifica eventos de su sesión] → Impacto acotado a estado/orden del panel y título; `session_id` validado como UUID; documentado como riesgo aceptado.
- [Sesiones vivas durante una recarga del paquete pierden eventos] → README: terminarlas con `k` y retomarlas con `R` (`R` rechaza una sesión viva). Con Guix la actualización llega al reiniciar Emacs, donde todas las sesiones mueren de todos modos.
- [`nc` local nuevo] → Error claro antes de lanzar; el paquete Guix del usuario debe añadir `netcat-openbsd`.
- [Variantes de `nc` que no cierran al recibir EOF del servidor] → El servidor siempre cierra tras procesar la línea; `timeout 60` recoge cualquier caso colgado. Probado ya en el modo remoto actual con `netcat-openbsd` y el `nc` de macOS.
- [Borrar un socket ajeno al limpiar] → Solo dentro del directorio 0700 propio y solo si la conexión se rechaza. Queda una carrera aceptada: si otro Emacs está entre `bind` y `listen` cuando se le prueba, su socket se borra; ese Emacs abre uno nuevo en su siguiente crear/retomar, y las sesiones que ya lanzó pierden eventos hasta retomarlas. La ventana es de microsegundos.
- [Socket con permisos abiertos por la umask entre crear y `chmod`] → El directorio 0700 ya impide el acceso a otros usuarios en ese intervalo.

## Migration Plan

Sin migración de datos: el registry no cambia. Tras actualizar y reiniciar Emacs, crear o retomar genera el `--settings` nuevo. Rollback: volver a la versión anterior del paquete; las sesiones lanzadas con la nueva deberán retomarse.
