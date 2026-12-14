# Tasks

## 1. Spikes en el host real (resolver riesgos antes de construir)

- [x] 1.1 S1: lanzar en `mac` `claude` 2.1.332 con un `--settings` que incluya los 10 eventos de `claude-manager-hooks--events` y el script incrustado (unos 15 KB). Verificación: registrar en D5 o en Risks si arranca, si avisa de eventos desconocidos y si los hooks se ejecutan.
- [ ] 1.2 S2: ejecutar `claude` vía `ssh -tt mac` dentro de eat con `TERM=eat-truecolor` (sin terminfo) y con `TERM=xterm-256color` más `COLORTERM=truecolor`, y comparar cómo se dibuja (colores, caracteres de caja, redimensionado). Verificación: valor elegido registrado en D9 y la pregunta abierta de `TERM` cerrada.
- [x] 1.3 S3: con `ssh -R ~/.cache/claude-manager/x.sock:<socket local> mac`, comprobar en el Mac que el socket queda en 0600 y es del usuario, y que otro uid no puede conectarse (o, si no hay otro usuario, que los permisos lo impiden). Verificación: resultado registrado en D3.
- [x] 1.4 S4: en una sesión `ssh -tt` con el `trap … ; cd … && claude` de D1, matar el ssh local (como lo hace `claude-code--kill-buffer`) y comprobar con `pgrep` en el Mac que no queda ningún `claude` vivo y que el socket se borró. Verificación: resultado registrado en D6.
- [x] 1.5 S5: simular un corte (parar el ssh local con `kill -STOP` o cortar la red) y medir cuánto tarda ssh en salir y con qué código, y si el `claude` remoto queda huérfano. Verificación: tiempo y código registrados en D6. Si el tiempo supera 60 s, ajustar `ServerAlive*`.
- [x] 1.6 S6: desde el Mac, enviar la petición de D5 con `/usr/bin/nc -U` (sin `-N`) por un socket reenviado hacia un Emacs local de prueba, y comprobar que el evento llega y que `nc` termina solo. Verificación: resultado registrado en D5.
- [ ] 1.7 S7 (manual, la hace el usuario con el Mac bloqueado o recién reiniciado sin entrar en la sesión gráfica): comprobar si `printf '%s\n' "$pw" | security unlock-keychain ~/Library/Keychains/login.keychain-db` lee la contraseña de stdin, sin tty (`ssh mac`) y con tty (`ssh -tt mac`), y que con una contraseña incorrecta `claude auth status` sigue en `loggedIn: false`. Verificación: resultado registrado en D11, y la pregunta abierta de S7 cerrada.
- [x] 1.8 Repetir S4 y S5 con el vigilante de D1: matar el `ssh` local con HUP, TERM y KILL, y simular un corte. Verificación: en S4, en ≤ 15 s no queda ningún proceso de la sesión ni su socket en el Mac; en S5, tiempo y código de salida registrados en D6.

## 2. Contrato de hospedaje: código de salida

- [x] 2.1 Añadir `claude-manager-host-exit-status` al contrato e implementarlo en el backend de `claude-code.el` (guardado en el sentinel) y en el backend falso. Verificación: un test nuevo de la suite de contrato comprueba nil mientras vive y el código exacto (0 y 3) tras `claude-manager-host-contract-finish`, y la suite pasa con los dos backends.

## 3. Módulo remoto: parseo, quoting y comprobación previa

- [x] 3.1 Crear `claude-manager-remote.el` con el parseo de rutas TRAMP (método `ssh`, usuario, host y puerto opcionales) y el rechazo con `user-error` de otros métodos y de rutas multi-hop. Verificación: tests ERT de `/ssh:mac:/x`, `/ssh:u@mac#2222:/x`, `/sudo::/x`, `/ssh:a|ssh:b:/x` y rutas locales.
- [x] 3.2 Quoting POSIX con comillas simples para la shell remota. Verificación: un test ERT pasa por `sh -c` argumentos con espacios, `'`, `"`, `$`, `` ` ``, `\`, saltos de línea y UTF-8, y comprueba que llegan idénticos.
- [x] 3.3 Crear `test/bin/ssh-stub` (D10): interpreta `-R S:L` como symlink, ignora `-o`, `-tt`, `-p` y `-l`, ejecuta el comando remoto en el HOME temporal y permite forzar el código 255. Añadir `netcat-openbsd` y `openssh` a `manifest.scm`. Verificación: un test ERT lanza el stub con un comando que escribe su cwd y sus argumentos y comprueba ambos.
- [x] 3.4 Script y analizador del preflight (D4): rutas absolutas resueltas con `$SHELL -lc`, `nc -U`, directorio existente y su ruta física, raíz git, conversación viva (`pgrep`) y creación del directorio de sockets con limpieza de huérfanos; `os` (`uname -s`), `security` en Darwin y `auth=ok|locked|none` tras `security unlock-keychain </dev/null` y `claude auth status`; al retomar, también el grupo de procesos de una conversación viva. Todo con un tope de 10 s y `user-error` que nombre el host y lo que falta (`auth=none`: «Claude Code no tiene la sesión iniciada en HOST»). Verificación: tests con `ssh-stub` para cada escenario de «Comprobación previa en el host remoto», incluido un host que no responde (stub que duerme), que debe fallar en ≤ 10 s, y para el escenario «Claude Code sin sesión iniciada en el remoto».
- [x] 3.5 Contraseña del llavero (D11): `password-read` con la clave `claude-manager:HOST`, verificación síncrona por stdin antes de lanzar, borrado de `password-cache` si falla, y entrega en el lanzamiento por el socket reenviado (`claude-manager-remote-password`, una sola vez por nonce y en base64). Verificación: tests con `ssh-stub` y un `security` falso para «Llavero ya desbloqueado», «Llavero bloqueado», «Contraseña incorrecta» y «Contraseña recordada»; un test comprueba que la contraseña no aparece en los argumentos del `ssh` lanzado ni en el buffer, y otro que una segunda petición con el mismo nonce no la devuelve.

## 4. Canal de eventos remoto

- [x] 4.1 Añadir el modo `--nc` a `bin/claude-manager-hook` (D5): valida las rutas dadas, arma la petición con `&_` y el espacio final y la envía desacoplada con `timeout 60 nc -U`. Verificación: tests de `claude-manager-hook-script-test.el` que pasan cada fixture por el modo `--nc` hacia un servidor de Emacs de prueba y comprueban que llega; con el socket ausente el script sale con código 0, sin salida y en menos de 1 s; un test fija que una petición sin el espacio final se descarta.
- [x] 4.2 Generar el `--settings` remoto: el comando de cada hook es `sh -c '<script>' claude-manager-hook ID S --nc …`, con las rutas del preflight. Verificación: un test ERT parsea el JSON, ejecuta el comando de un evento con `sh -c` y un fixture contra un servidor de prueba, y comprueba que el evento llega.

## 5. Lanzar, terminar y retomar sesiones remotas

- [x] 5.1 En `claude-manager-core`, el camino remoto de `claude-manager-create`: preflight, socket con nonce, comando remoto de D1 (vigilante, `trap`, desbloqueo del llavero en Darwin, `cd`, `TERM`, `claude` absoluto, `--session-id`, `--settings`), segunda instancia del backend con `:program` igual a `claude-manager-ssh-program`, tags desde la raíz git (D8) y `:dir` con la ruta TRAMP canónica. Verificación: test de pipeline con `ssh-stub` y `claude-pipeline-stub` que recorre ESPERA → TRABAJANDO → NECESITA-PERMISO → TRABAJANDO → TERMINÓ, comprueba el cwd remoto con un directorio con espacios y `'`, y comprueba los tags y que `~/.claude/settings.json` del HOME «remoto» no cambia.
- [x] 5.2 Fin por pérdida de conexión: marca `:lost-connection` en memoria cuando una sesión remota sale con 255, y etiqueta «MUERTA (conexión)» en el panel sin cambiar el orden. Verificación: tests ERT con `ssh-stub` forzando 255 (con marca) y 0 (sin marca), y un test del panel con la etiqueta.
- [x] 5.3 Retomar una sesión remota: preflight con comprobación de conversación viva y relanzamiento con `--resume`, conservando el nombre y los tags. Si la conversación sigue viva, `y-or-n-p` para terminarla (TERM al grupo, espera de hasta 10 s, `ssh` con tope de 15 s) antes de relanzar. Verificación: tests con `ssh-stub` para «Retomar tras un corte», «La conversación sigue viva en el remoto», «El usuario rechaza terminar el proceso remoto», «El usuario acepta terminar el proceso remoto», «El proceso remoto no termina» y «Retomar sin dependencias remotas».
- [x] 5.4 Dos sesiones remotas en el mismo host y directorio con sockets distintos. Verificación: test de pipeline con dos sesiones que comprueba que cada evento cambia solo su propia fila.
- [x] 5.5 Vigilante de D1. Verificación: test con `ssh-stub` que mata el `ssh` (el stub hace de `sshd-session`) y comprueba que en ≤ 15 s no queda el proceso remoto ni el socket; y otro que, en una salida normal, no queda el vigilante vivo.

## 6. Título y no bloqueo

- [x] 6.1 Lectura asíncrona del título remoto (D7): `ssh … tail -c 65536`, timeout de 15 s, una sola lectura en curso por sesión, sin TRAMP. Verificación: tests con `ssh-stub` y los fixtures de `test/fixtures/transcripts/` (con título, sin título, archivo ausente, host que no responde), y un test que comprueba que la función que agenda la lectura vuelve en menos de 50 ms con un stub que duerme 5 s.
- [x] 6.2 Abrir el panel y cargar el registro con sesiones remotas sin tocar la red. Verificación: un test ERT carga un registro con entradas `/ssh:` con `tramp-mode` deshabilitado y comprueba que el panel se dibuja con esas sesiones MUERTAS, y un test de ida y vuelta del registro con `:dir` remoto y `:version 1`.

## 7. Documentación e integración

- [x] 7.1 Documentar en `README.md` las sesiones remotas: requisitos del remoto, uso con `/ssh:host:/ruta`, alias de `~/.ssh/config`, «MUERTA (conexión)» y limitaciones (sin multi-hop, sin persistencia tras un corte). Verificación: los comandos documentados coinciden con los nombres reales de las funciones y las variables.
- [x] 7.2 Test opcional `:ssh` contra un host real definido por `CLAUDE_MANAGER_TEST_SSH_HOST`: preflight y entrega de eventos, ejecutando el comando de hook generado por el socket reenviado real (sin lanzar `claude`; eso queda en 7.3). Verificación: `make test` lo omite sin la variable, y con `CLAUDE_MANAGER_TEST_SSH_HOST=mac` pasa.
- [ ] 7.3 Prueba manual contra `mac` con `claude` real: crear, prompt, permiso, Stop, título, `k` (sin procesos ni socket en el Mac después), corte de red, `R` con el proceso anterior vivo, y crear con el llavero bloqueado. Verificación: resultado registrado en este archivo con la fecha, las versiones de `claude` y el `sha256sum` de `~/.claude/settings.json` del Mac antes y después.
- [x] 7.4 `make compile` sin warnings, `make lint` limpio y `make test` en verde dentro de `guix shell --pure -m manifest.scm`. Verificación: salida de los tres comandos.

## Workflow follow-up

- Abrir el PR de `feat/add-remote-sessions` hacia `dev` en inglés.
- Archivar el cambio después de la revisión y sincronizar `openspec/specs/remote-sessions/spec.md`.
