# Design

## Context

Ver `proposal.md` (Why) y `specs/remote-sessions/spec.md` (requisitos).

Hechos verificados el 2026-12-14 que condicionan el diseño:

- **Lanzamiento.** `claude-code--start` llama a `eat-make program switches`, y `eat-exec` crea el proceso con `make-process … :command ("/usr/bin/env" "sh" "-c" "stty …; exec \"$@\"" ".." program switches…) :file-handler t` (eat 0.9.4, eat.el:6976). No pasa por una shell del usuario: los argumentos llegan intactos a `program`.
- **eat con un `default-directory` TRAMP.** Por ese `:file-handler t`, TRAMP lanza el proceso en el remoto: se probó contra `mac`, con pty y propagando el código de salida. Por ese camino, sin embargo, no hay forma de añadir `-R`, `claude-code--start` hace un `executable-find` local y `TERMINFO` apunta a `/gnu/store`.
- **Costo de TRAMP**, una muestra de cada caso (no es un benchmark): conectar en frío y hacer un `stat` tardó 0,89 s; un `stat` con la conexión ya abierta, 0,25 s. Ambas son llamadas síncronas, así que bloquean Emacs.
- **Host `mac`** (macOS 27.2.1, arm64, OpenSSH 10.5p1):
  - con `ssh mac cmd`, el PATH es `/usr/bin:/bin:/usr/sbin:/sbin`;
  - `claude` 2.1.332 está en `/opt/homebrew/bin`, que solo aparece con `$SHELL -l` (zsh); en local hay 2.1.346;
  - hay `/usr/bin/jq` (1.7.1-apple), `/usr/bin/base64` (BSD), `/usr/bin/timeout` y `/usr/bin/nc`, la variante de Apple, que acepta `-U` pero no tiene `-N`;
  - `sshd_config` no cambia ningún valor de `StreamLocal*`, `AllowTcpForwarding` ni `ClientAlive*`, así que rigen los valores por defecto: reenvío de sockets Unix permitido, `StreamLocalBindUnlink no` y `ClientAliveInterval 0`.
- **Protocolo del servidor de Emacs**, probado con `nc -U -N` (netcat-openbsd) contra Emacs 31.1:
  - `-nowait -eval (claude-manager-hook-receive&_"ID"&_"B64") ` seguido de un salto de línea evalúa la llamada, y el servidor responde `-emacs-pid N` y `-print nil&n` y cierra la conexión;
  - cada argumento **debe terminar en espacio**: sin él, el servidor registra `request did not end in SPC` y descarta la petición sin avisar.
- **`sun_path` en macOS** admite 104 bytes. `$TMPDIR` mide unos 49 caracteres, y con un UUID y un sufijo se pasa del límite.

Resultados de los spikes contra `mac` (2026-12-14):

- **S1 (`--settings` grande):** un JSON de unos 27 KB, con el script incrustado en los 10 eventos, se acepta. `claude` 2.1.332 no conoce `Interrupt`: avisa («Unknown hook event "Interrupt" was ignored»), ignora esa entrada y aplica el resto. Los hooks se ejecutan: llegaron `UserPromptSubmit`, `StopFailure` y `SessionEnd`. No hace falta filtrar eventos por versión.
- **Autenticación:** por `ssh`, con o sin `-tt` y con `$SHELL -lc`, `claude auth status` da `loggedIn: false`. Las credenciales están en el llavero (`security find-generic-password -s "Claude Code-credentials"` las encuentra), pero `security show-keychain-info` falla con `User interaction is not allowed`. En la misma conexión, `security unlock-keychain </dev/null` (o con una contraseña incorrecta) devuelve 0 y después `loggedIn` pasa a `true`: con la sesión gráfica abierta el llavero ya está desbloqueado y la llamada solo lo habilita para esa sesión de seguridad. El efecto dura solo esa conexión. El código de salida de `security` no sirve para saber si funcionó; hay que mirar `claude auth status`. No se probó con el llavero bloqueado de verdad (S7).
- **S3 (permisos):** el socket reenviado queda en `srw-------`, del usuario. No se pudo probar con otro uid (`sudo` pide contraseña). Al terminar `ssh` el socket **no** se borra.
- **S4 (terminar):** al matar el `ssh` local con HUP, TERM o KILL, el `sshd-session` del pty termina, pero la shell de `-c` y su hijo siguen vivos, adoptados por launchd, 22 s después; el `trap … HUP` no se ejecuta y el socket queda. En macOS el cierre del pty no entrega SIGHUP a la sesión. Por eso existe el vigilante de D1. Repetido con el vigilante (tarea 1.8, `sleep` en lugar de `claude`): con HUP, TERM y KILL al `ssh` local, el proceso remoto y el socket desaparecen en 2 a 3 s; tras una salida normal no queda el vigilante. Con la forma final (`exec /bin/sh -c`, grupo tomado con `ps -o pgid=` y padre del líder con `ps -o ppid=`), repetido contra `mac` con zsh como shell de login: HUP y KILL al `ssh` local dejan el remoto sin proceso ni socket en 2 a 3 s.
- **S6 (`nc` de Apple):** sin `-N`, entrega el evento y termina solo en menos de 1 s, tras `-emacs-pid N` y `-print nil&n`. Sin el espacio final, el servidor responde solo `-emacs-pid` y descarta la petición.

## Goals / Non-Goals

**Goals:**
- Reutilizar sin cambios el backend de `claude-code.el`, la máquina de estados, el handler y el panel. Lo remoto debe ser un camino de lanzamiento y un transporte de eventos, no un segundo sistema.
- Que el canal de eventos remoto comparta el destino de la sesión: nace y muere con su conexión SSH.
- Cero estado persistente en el remoto, salvo los sockets de las sesiones vivas y su directorio.

**Non-Goals:**
- Sobrevivir a la caída de la conexión manteniendo vivo el proceso remoto (tmux o dtach).
- Usar TRAMP como transporte del proceso o de los eventos.
- Compartir una sola conexión SSH entre sesiones (ControlMaster).

## Decisions

### D1. El mismo backend, con `ssh` como programa
Una sesión remota usa una segunda instancia del backend existente, `(claude-manager-host-claude-code-create :program "ssh")`, y la llama con:

- `dir` = un directorio local (el HOME del usuario);
- `args` = `-tt -o ExitOnForwardFailure=yes -o ServerAliveInterval=15 -o ServerAliveCountMax=3 -o ConnectTimeout=10 -R <S>:<L> [-p PORT] [-l USER] HOST -- <comando remoto>`.

El comando remoto es una sola cadena, que la shell de login del usuario interpreta con `-c`:

`p=$PPID; ( while kill -0 "$p" 2>/dev/null; do sleep 5; done; rm -f <S>; kill -HUP -$$; sleep 5; kill -KILL -$$ ) & w=$!; trap 'kill "$w" 2>/dev/null; rm -f <S>' EXIT; [<desbloqueo D11>;] cd <DIR> && TERM=<term> <claude-abs> <args de claude…>`

Todos los valores van entre comillas simples con el quoting POSIX de D2. No se usa `exec`, porque la shell tiene que seguir viva para el `trap` y el vigilante.

- **Vigilante:** S4 mostró que en macOS, al cerrarse la conexión, la shell y `claude` quedan huérfanos. El vigilante comprueba cada 5 s que el `sshd-session` padre (`$PPID`, guardado antes del subshell) sigue vivo. Cuando muere, borra el socket y termina el grupo de procesos de la shell (HUP y, 5 s después, KILL). Con `-tt` la shell de `-c` es líder de su grupo, y `claude` y el vigilante están en él. En una salida normal, el `trap … EXIT` mata al vigilante y borra el socket. Hay que verificarlo de nuevo (tarea 1.8).
- **Límite:** el vigilante depende de que `sshd` note el cierre. Si se corta la red, con `ClientAliveInterval 0` el `sshd-session` puede seguir vivo hasta que actúe el keepalive TCP, y con él la sesión huérfana (ver D6).
- **Desbloqueo del llavero:** solo si el preflight dijo `os=Darwin`; ver D11.

- **Alternativa A:** `default-directory` TRAMP y que eat lance por `:file-handler`. Se descarta porque no permite `-R`, acopla el lanzamiento a TRAMP y a eat a la vez, y deja un `executable-find` local y un `TERMINFO` local.
- **Alternativa B:** un script wrapper en `claude-code-program`. Es equivalente, pero suma un archivo y doble quoting sin ganar nada, porque eat ya recibe argv sin pasar por una shell.
- **Alternativa C:** un backend nuevo sobre eat. Perdería el keymap y las caras de `claude-code.el`, que son la razón del backend actual.
- **Dependencia de internals de `claude-code.el`:** ninguna nueva respecto a hoy.
- **Coste aceptado:** el buffer se nombra con el directorio local, no con el remoto. Es cosmético.

### D2. Módulo `claude-manager-remote.el`
Concentra todo lo propio de SSH, para que el resto del paquete solo pregunte si un `dir` es remoto (`file-remote-p` sobre la cadena, sin conectar):

- **`--parse`:** interpreta `/ssh:[user@]host[#port]:/ruta` con `tramp-dissect-file-name`. Rechaza con `user-error` otros métodos y rutas multi-hop.
- **`--quote`:** quoting POSIX con comillas simples (`'` pasa a ser `'\''`). No se usa `shell-quote-argument`, que depende del sistema local y no del remoto.
- **`--preflight`** (D4), **`--settings`** (D5) y **`--read-title`** (D7).

### D3. Un socket reenviado por lanzamiento
- **Ruta remota:** `~/.cache/claude-manager/<id-emacs>-<nonce>.sock`, con la `~` ya expandida por el preflight; en `mac` mide 84 bytes, por debajo del límite de 104. El nonce son 8 caracteres hexadecimales aleatorios.
- **Por qué el nonce:** `StreamLocalBindUnlink` del lado remoto lo decide el `sshd_config`, que lo tiene en `no`, así que un socket huérfano impediría el bind. Además, retomar usa el mismo id de Emacs.
- **Permisos:** el preflight crea el directorio con `mkdir -m 700` y comprueba que es del usuario. Si ya existe y es del usuario, lo deja en 0700 con `chmod`; si es de otro usuario, `user-error` que nombra el host y el directorio. Con `StreamLocalBindMask 0177`, valor por defecto del cliente, el socket queda en 0600.
- **Limpieza:** el `trap` de D1 borra el socket al salir, y el preflight borra los `<id-emacs>-*.sock` de una sesión que no tiene proceso vivo.
- **`ExitOnForwardFailure=yes`:** si el reenvío falla, por ejemplo porque sshd lo tiene desactivado, ssh termina y el error se ve en el buffer. Es mejor que una sesión sin eventos, clavada en ESPERA.
- **`<L>`** es el socket del servidor local, `claude-manager-hooks-socket`.
- **Alternativa:** reenvío TCP con `server-use-tcp`. Se descarta porque obliga a un archivo de autenticación y abre un puerto.
- **Alternativa:** un túnel compartido por host (un `ssh -N -R` aparte, o `-O forward` sobre ControlMaster). Se descarta porque tiene su propio ciclo de vida y su propia reconexión, y no comparte el destino de la sesión.

### D4. Comprobación previa: un solo `ssh`, síncrono y con tope de tiempo
Al crear o retomar se ejecuta, con `call-process` y un tope de 10 s, `ssh -o BatchMode=yes -o ConnectTimeout=5 [opts] HOST -- <script>`. El script corre con `$SHELL -lc` para que el PATH incluya el de login, y devuelve líneas `clave=valor`:

- `os`, de `uname -s`;
- la ruta absoluta de `claude`, `jq`, `base64`, `timeout` y `nc` (`command -v`), y en Darwin también `security`;
- `auth`: en Darwin ejecuta antes `security unlock-keychain </dev/null`, luego `claude auth status`. Da `ok` si `loggedIn` es true, `locked` si es Darwin y false, y `none` en otro caso. El código de salida de `security` se ignora (ver Context);
- si `nc` acepta `-U`;
- `HOME` y, con `cd DIR && pwd -P`, si el directorio existe y cuál es su ruta física;
- `git -C DIR rev-parse --show-toplevel`, solo al crear (para los tags, D8);
- al retomar, si hay un proceso vivo con `--session-id ID` o `--resume ID` (`pgrep -f`), y su grupo de procesos;
- además, crea el directorio de sockets y borra los sockets huérfanos de la sesión.

Si falta algo, `user-error` nombrando el host y lo que falta. `auth=none` es un `user-error` que dice que `claude` no tiene la sesión iniciada en ese host; `auth=locked` pasa a D11. Las rutas absolutas resueltas se usan en el lanzamiento y en los hooks, igual que hoy `claude-manager-hooks-programs` resuelve las rutas locales al lanzar.

- **Por qué síncrono:** lo dispara el usuario, tarda alrededor de 1 s y tiene un tope. Hacerlo asíncrono obligaría a crear y retomar en dos fases, sin que el usuario gane nada.
- **Alternativa:** comprobar con TRAMP (`file-directory-p`, `executable-find … t`). Se descarta porque son varias llamadas síncronas de unos 0,25 s cada una y pueden quedarse colgadas hasta `tramp-connection-timeout`.

### D5. Script de hook incrustado en el comando, con entrega por `nc`
- **Sesiones remotas:** el comando de cada hook es `sh -c '<contenido de bin/claude-manager-hook>' claude-manager-hook ID S --nc JQ BASE64 TIMEOUT NC`, con las rutas del preflight.
- **Sesiones locales:** se mantiene el comando actual, con la ruta del script local y la entrega con `emacsclient`.
- **Cambios en el script:** se añade un modo `--nc`, que valida y usa las rutas dadas igual que el modo de 6 argumentos. En ese modo construye la petición `-nowait -eval (claude-manager-hook-receive&_"ID"&_"B64") ` más un salto de línea (ID es un UUID ya validado y B64 solo lleva `[A-Za-z0-9+/=]`, así que basta con convertir los espacios en `&_`). La envía con `timeout 60 nc -U S`, desacoplado y con la salida y los errores en `/dev/null`, igual que hoy.
- **Cierre de la conexión:** con `-nowait` el servidor cierra tras responder, así que `nc` termina sin necesitar `-N`. Confirmado con el `nc` de Apple (S6).
- **Por qué incrustado:** no hay nada que instalar ni versionar en el remoto, y el texto que se ejecuta es el del archivo, que ya cubren los tests del script. El coste es un `--settings` de unos 15 KB.
- **Alternativa:** instalar una sola vez `~/.cache/claude-manager/hook-<sha256>.sh`. Era el plan B si el JSON grande daba problemas; S1 mostró que no los da.
- **Por qué `nc` y no `emacsclient`:** el remoto no necesita Emacs. A cambio dependemos del protocolo interno de `server.el` (Ley de Hyrum), así que un test de integración contra un servidor real fija el formato, incluido el espacio final.

### D6. Fin del proceso: código de salida y conexión perdida
- **Contrato de hospedaje:** se añade una operación, `claude-manager-host-exit-status (handle)`, que devuelve el código de salida, o nil mientras el proceso vive. El backend de `claude-code.el` lo guarda en el sentinel, y el backend falso también lo implementa.
- **Detección:** si la sesión es remota y ssh salió con 255, `core` marca la sesión como `:lost-connection t`, solo en memoria. El panel muestra entonces «MUERTA (conexión)», aunque el estado siga siendo `dead`: el orden y la máquina de estados no cambian.
- **Tiempo:** `ServerAliveInterval=15` y `ServerAliveCountMax=3` detectan el corte en unos 45 s, dentro de los 60 s que pide la spec.
- **S5 medido (2026-12-14, contra `mac`, tareas 1.5 y 1.8):** corte simulado congelando con SIGSTOP un `nc` usado como `ProxyCommand` (el tráfico se detiene en ambos sentidos, sin root), con `sleep` en lugar de `claude`. El `ssh` local salió con **255 a los 56 s**: dentro de los 60 s, con poco margen. En el remoto, el proceso y el socket **siguen vivos** 30 s después: `sshd` no detecta el corte (`ClientAliveInterval 0`) y el vigilante no se dispara, porque su `sshd-session` sigue vivo. Ese huérfano es el caso que cubre la oferta de terminarlo al retomar.
- **Prueba con `claude` real (2026-12-14, contra `mac`, `claude` 2.1.332, tareas 1.2 y 7.3):** manejada desde un Emacs en batch que escribe en el terminal eat.
  - Funciona: crear (0,4 s), un turno completo `working` → `done` con los hooks llegando por el socket reenviado, `k` sin proceso ni socket remoto en menos de 1,5 s, corte de red → «MUERTA (conexión)» en 46–58 s, `R` con huérfano vivo (pregunta y retoma), `~/.claude/settings.json` del Mac sin cambios. Repetido en Emacs `-nw` (con bucle de comandos): Stop → temporizador de inactividad → `tail` remoto → título «Confirmación simple» en el panel. Con `--permission-mode default`: la sesión pasa a `needs-permission`, al aprobar vuelve a `working` y termina en `done` (el archivo pedido se creó en el Mac).
  - TERM: ver D9 (S2).
  - **Defecto 1:** con `-tt`, `security unlock-keychain` lee la contraseña de la tty y no de la entrada estándar, así que el lanzamiento queda detenido en `password to unlock default:` hasta que se pulsa Enter. Afecta también a la contraseña del minibuffer (D11), que se escribe por la entrada estándar y se ignora. El preflight no lo sufre porque no tiene tty. Probado en `mac`: con `perl -MPOSIX -e 'POSIX::setsid(); exec @ARGV' security unlock-keychain` (sin tty de control) lee la entrada estándar y no se detiene. **Corregido:** el lanzamiento ejecuta `security` así (sin perl, tal cual); repetido contra `mac`: la sesión arranca sin el aviso de contraseña.
- **S7 (2026-12-14, tareas 1.7 y 7.3, cerrada con limitación):** con el llavero de `mac` bloqueado (`security show-keychain-info` responde «User interaction is not allowed»), `claude auth status` por ssh sigue en `loggedIn: true`: este `claude` guarda las credenciales en `~/.claude/.credentials.json` y no las lee del llavero. En este Mac la vía de la contraseña nunca se activa, y no se movió ese archivo para forzarla. Lo que sí está verificado: sin tty, `security` lee la entrada estándar (S1 y el preflight); con `-tt`, solo si se ejecuta sin terminal de control, y eso hace el lanzamiento (Defecto 1). La contraseña correcta, la incorrecta y el reintento quedan cubiertos solo por los tests con el `security` falso, que ahora imita la lectura de la tty de macOS. Que la contraseña del minibuffer desbloquee un llavero real no se ha visto.
  - **Defecto 2:** el `claude` 2.1.332 del Mac no conoce el evento `Interrupt` y muestra «Settings Warning» al arrancar, que hay que cerrar con Enter; el resto de hooks sigue activo. El `claude` local (2.1.346) sí lo acepta. `claude update` en el Mac no actualiza: lo instala el cask `claude-code` de Homebrew, que va en 2.1.332; el aviso desaparecerá cuando ese cask llegue a una versión que conozca `Interrupt` (o cambiando al cask `claude-code@latest`).
- **Retomar con un proceso vivo:** si el preflight encuentra con `pgrep` un `claude` vivo de esa conversación (por ejemplo, tras un corte que `sshd` no detectó), `core` pregunta con `y-or-n-p` si terminarlo. Si no, `user-error` que dice que la conversación sigue activa en el host. Si sí, un segundo `ssh` síncrono, con tope de 15 s, manda TERM al grupo de procesos encontrado, espera hasta 10 s a que desaparezca y, si sigue, `user-error` sin lanzar nada. Solo entonces se lanza con `--resume`.
- **Terminar:** `claude-code--kill-buffer` mata el ssh local. S4 mostró que eso **no** basta en macOS: lo cubre el vigilante de D1, que termina la sesión remota en unos 5 a 10 s.

### D7. Título remoto: lectura asíncrona
Cuando llega `Stop` o `StopFailure` en una sesión remota, `core` lanza `make-process` con `ssh -o BatchMode=yes -o ConnectTimeout=5 HOST -- tail -c 65536 <transcript_path entre comillas>`:

- un timer la mata a los 15 s;
- el sentinel pasa la salida por `claude-manager-naming--line-title` y aplica `--update-title`;
- solo puede haber una lectura en curso por sesión.

Los fallos se ignoran y queda el nombre de respaldo. TRAMP no interviene: con conexión abierta bloquearía unos 0,25 s en cada turno.

### D8. Tags y persistencia sin tocar el formato
- **Tags:** salen del `git rev-parse --show-toplevel` del preflight, con la misma regla que D7 de la primera versión (raíz, más la hoja si es distinta). Fuera de un repositorio, solo la hoja. `project.el` no se usa en remoto porque pasaría por TRAMP de forma síncrona.
- **`:dir`:** guarda la ruta TRAMP canónica, `/ssh:mac:/Users/hector/proyecto`. No hay clave nueva ni cambio de `:version 1`, porque `file-remote-p` sobre la cadena basta para saber que la sesión es remota.
- **Cargar el registro y abrir el panel** no tocan la red: solo trabajan con cadenas (`naming--leaf` funciona igual sobre rutas TRAMP).
- **Compatibilidad hacia atrás:** si una versión anterior lee el registro, la entrada es válida, pero al retomarla lanzaría por TRAMP sin hooks funcionales. La sesión no recibiría eventos, aunque no se pierden datos. Se acepta porque es un solo usuario y no hay distribución.
- **Alternativa:** `:host` más un `:dir` local. Fallaría de forma más limpia ante una versión antigua, pero duplica la identidad del directorio y rompe con la forma de trabajar de Emacs.

### D9. `TERM` en el remoto
El remoto no tiene la terminfo de eat. El comando remoto fija `TERM=xterm-256color` y `COLORTERM=truecolor`, configurable con `claude-manager-remote-term`. **S2 (2026-12-14, contra `mac`, `claude` 2.1.332, Emacs `-nw`):** `mac` no tiene la terminfo `eat-truecolor`. Con `TERM=eat-truecolor` `claude` arranca, pero dibuja menos: 156 caracteres de caja frente a 160 y 4 colores distintos en las caras de eat frente a 5. Con `xterm-256color` no quedan secuencias de escape sueltas. Se queda `xterm-256color`. Los colores se contaron en las caras del buffer; nadie los miró en pantalla.

### D11. Contraseña del llavero desde el minibuffer
Si el preflight devuelve `auth=locked`, el llavero del Mac está bloqueado de verdad (por ejemplo, tras reiniciar sin entrar en la sesión gráfica):

- **Pedirla:** `core` la pide con `password-read` (`read-passwd` más `password-cache`), con la clave `claude-manager:<host>`. Es el mecanismo que usa TRAMP, y respeta `password-cache-expiry`.
- **Entregarla:** el comando remoto de D1 la pide por el socket reenviado, ya existente, con `nc -U <S>` y la petición `-eval (claude-manager-remote-password&_"NONCE") `. Emacs responde con la contraseña en base64 solo una vez por nonce, y solo si ese nonce espera una contraseña. El remoto la decodifica con `base64 -D` y la pasa a `security unlock-keychain` por stdin con `printf` (builtin). No aparece en argumentos, disco ni pty, y no se depende del texto del prompt de macOS.
- **Verificar antes de lanzar:** con la contraseña leída, un `ssh -o BatchMode=yes` síncrono (sin tty, tope de 10 s) se la pasa por stdin a `security unlock-keychain` y ejecuta `claude auth status`. Si sigue en false, se borra de `password-cache` y se lanza un `user-error` que nombra el host, sin lanzar nada ni registrar fila. Así una contraseña incorrecta se detecta antes de crear nada, como cualquier otro fallo del preflight.
- **Fallo al lanzar:** si aun así el desbloqueo de la sesión falla (por ejemplo, el llavero se volvió a bloquear entre medias), el comando remoto escribe `claude-manager: keychain-unlock-failed` y sale con 3. La sesión queda MUERTA como cualquier salida de `claude`, y la contraseña se borra de `password-cache`.
- **Sin verificar (S7):** que `security unlock-keychain` lea la contraseña de stdin con el llavero bloqueado, sin tty (verificación) y con tty (`-tt`, lanzamiento). Si con tty la lee de `/dev/tty`, el comando remoto la ejecuta con la entrada y la salida redirigidas y sin terminal de control; si tampoco funciona, hay que volver a decidir.
- **Alternativa:** detectar el prompt de macOS en el buffer de eat y enviar la contraseña con `process-send-string`. Se descarta: depende del texto del prompt, compite con eat por la salida y, si la contraseña llega antes de que se desactive el eco, se ve en la terminal.
- **Alternativa:** un token de `claude setup-token` exportado como `CLAUDE_CODE_OAUTH_TOKEN`. Se descarta porque obliga a guardar un secreto de larga vida en el remoto.

### D10. Tests
- **`test/bin/ssh-stub`.** El backend lo usa a través de `claude-manager-ssh-program`. El stub:
  - interpreta `-R S:L`: crea S como symlink a L y **no** lo borra al salir, igual que `ssh` real (S3); si S ya existe o falta su directorio, sale con 255, como `ExitOnForwardFailure=yes`;
  - ignora `-o`, `-tt`, `-p` y `-l`;
  - ejecuta el comando remoto con `sh -c` en un HOME temporal, que hace de «remoto»;
  - simula el preflight con un PATH controlado y deja forzar el código 255;
  - simula `uname` y un `security`/`claude auth status` falsos para los casos `ok`, `locked` (con contraseña correcta e incorrecta) y `none`.
- **El `claude` remoto** es `test/bin/claude-pipeline-stub`. Ejecuta el comando de hook real (el script incrustado con `--nc`) y requiere `netcat-openbsd` en `manifest.scm`.
- **Suite de contrato de hospedaje** contra el backend con `:program ssh-stub`.
- **Unitarios:** quoting (espacios, `'`, `$`, comillas dobles, saltos de línea, UTF-8), parseo TRAMP y rechazos, el analizador de la salida del preflight y la marca «MUERTA (conexión)».
- **Tests del protocolo con `nc`:** entrega correcta, y que un mensaje sin el espacio final se descarte. Este último documenta la Ley de Hyrum.
- **Test `:ssh` contra un host real**, desactivado por defecto: se activa con `CLAUDE_MANAGER_TEST_SSH_HOST` (por ejemplo `mac`; en esta máquina no hay `sshd`). Cubre el preflight y la entrega de eventos ejecutando el comando de hook generado por el socket reenviado real; no lanza `claude`, porque el preflight resuelve el `claude` real del PATH de login. El lanzamiento en un host real lo cubre la prueba manual 7.3.

## Risks / Trade-offs

- [Versiones distintas de `claude` (remoto 2.1.332, local 2.1.346)] → S1: el remoto ignora `Interrupt` con un aviso y acepta el resto. Se acepta el aviso; no se filtra por versión.
- [El socket reenviado es el servidor de Emacs, que evalúa cualquier expresión] → Cualquier proceso del mismo uid en el remoto puede ejecutar código en el Emacs local mientras la sesión vive. Ya era así con el socket local; el socket es 0600 (S3). Se acepta: el usuario remoto es el mismo usuario.
- [La contraseña del llavero pasa por el socket] → Solo una vez por nonce y solo si se pidió; en el remoto vive en una variable de shell y se entrega por stdin. Pendiente de S7.
- [Tras un corte que `sshd` no detecta, el `claude` remoto puede seguir vivo horas] → Al retomar se ofrece terminarlo (D6).
- [El protocolo de `server.el` es interno] → Test de integración que fija el formato. Si cambia, el síntoma es que no llegan eventos remotos, no un fallo de Emacs.
- [Un `claude` huérfano tras un corte puede seguir escribiendo el transcript] → Comprobación con `pgrep` al retomar (D6). Solo se termina si el usuario lo acepta.
- [Variantes de `nc`: GNU netcat no tiene `-U` y el de Apple no tiene `-N`] → El preflight comprueba `-U`, y el diseño no depende de `-N` (S6).
- [El preflight bloquea Emacs hasta 10 s si el host no responde] → Solo ocurre en una acción del usuario, con tope y mensaje. La spec lo acota a 10 s.
- [El `--settings` con el script incrustado mide unos 15 KB y se ve en `ps` y en `/hooks`] → Es aceptable. El plan B es el script instalado con el hash en el nombre (D5).
- [El `trap` y el vigilante impiden usar `exec`: hay una shell intermedia entre sshd y `claude`] → S4 mostró que el cierre del pty no entrega SIGHUP en macOS; el vigilante termina el grupo. Se verifica en la tarea 1.8.
- [El nombre del buffer muestra el directorio local] → Es cosmético. Se puede ajustar más adelante con `claude-code--buffer-name` si molesta.

## Migration Plan

No hay migración: el formato del registro no cambia y las sesiones locales siguen igual. Para revertir basta con quitar el módulo y el camino remoto. Las entradas remotas ya guardadas quedarían como sesiones MUERTAS que no se pueden retomar y que se pueden olvidar con `x`.

## Open Questions

- Si el nombre del buffer de una sesión remota debe incluir el host. Es cosmético y no afecta a la spec.
