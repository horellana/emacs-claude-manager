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

`trap 'rm -f <S>' EXIT HUP TERM; cd <DIR> && TERM=<term> <claude-abs> <args de claude…>`

Todos los valores van entre comillas simples con el quoting POSIX de D2. El `trap` limpia el socket como mejor esfuerzo, por eso no se usa `exec`.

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
- **Permisos:** el preflight crea el directorio con `mkdir -m 700` y comprueba que es del usuario. Con `StreamLocalBindMask 0177`, valor por defecto del cliente, el socket queda en 0600.
- **Limpieza:** el `trap` de D1 borra el socket al salir, y el preflight borra los `<id-emacs>-*.sock` de una sesión que no tiene proceso vivo.
- **`ExitOnForwardFailure=yes`:** si el reenvío falla, por ejemplo porque sshd lo tiene desactivado, ssh termina y el error se ve en el buffer. Es mejor que una sesión sin eventos, clavada en ESPERA.
- **`<L>`** es el socket del servidor local, `claude-manager-hooks-socket`.
- **Alternativa:** reenvío TCP con `server-use-tcp`. Se descarta porque obliga a un archivo de autenticación y abre un puerto.
- **Alternativa:** un túnel compartido por host (un `ssh -N -R` aparte, o `-O forward` sobre ControlMaster). Se descarta porque tiene su propio ciclo de vida y su propia reconexión, y no comparte el destino de la sesión.

### D4. Comprobación previa: un solo `ssh`, síncrono y con tope de tiempo
Al crear o retomar se ejecuta, con `call-process` y un tope de 10 s, `ssh -o BatchMode=yes -o ConnectTimeout=5 [opts] HOST -- <script>`. El script corre con `$SHELL -lc` para que el PATH incluya el de login, y devuelve líneas `clave=valor`:

- la ruta absoluta de `claude`, `jq`, `base64`, `timeout` y `nc` (`command -v`);
- si `nc` acepta `-U`;
- `HOME` y, con `cd DIR && pwd -P`, si el directorio existe y cuál es su ruta física;
- `git -C DIR rev-parse --show-toplevel`, solo al crear (para los tags, D8);
- al retomar, si hay un proceso vivo con `--session-id ID` o `--resume ID` (`pgrep -f`);
- además, crea el directorio de sockets y borra los sockets huérfanos de la sesión.

Si falta algo, `user-error` nombrando el host y lo que falta. Las rutas absolutas resueltas se usan en el lanzamiento y en los hooks, igual que hoy `claude-manager-hooks-programs` resuelve las rutas locales al lanzar.

- **Por qué síncrono:** lo dispara el usuario, tarda alrededor de 1 s y tiene un tope. Hacerlo asíncrono obligaría a crear y retomar en dos fases, sin que el usuario gane nada.
- **Alternativa:** comprobar con TRAMP (`file-directory-p`, `executable-find … t`). Se descarta porque son varias llamadas síncronas de unos 0,25 s cada una y pueden quedarse colgadas hasta `tramp-connection-timeout`.

### D5. Script de hook incrustado en el comando, con entrega por `nc`
- **Sesiones remotas:** el comando de cada hook es `sh -c '<contenido de bin/claude-manager-hook>' claude-manager-hook ID S --nc JQ BASE64 TIMEOUT NC`, con las rutas del preflight.
- **Sesiones locales:** se mantiene el comando actual, con la ruta del script local y la entrega con `emacsclient`.
- **Cambios en el script:** se añade un modo `--nc`, que valida y usa las rutas dadas igual que el modo de 6 argumentos. En ese modo construye la petición `-nowait -eval (claude-manager-hook-receive&_"ID"&_"B64") ` más un salto de línea (ID es un UUID ya validado y B64 solo lleva `[A-Za-z0-9+/=]`, así que basta con convertir los espacios en `&_`). La envía con `timeout 60 nc -U S`, desacoplado y con la salida y los errores en `/dev/null`, igual que hoy.
- **Cierre de la conexión:** con `-nowait` el servidor cierra tras responder, así que `nc` termina sin necesitar `-N`. Hay que confirmarlo con el `nc` de Apple (S6).
- **Por qué incrustado:** no hay nada que instalar ni versionar en el remoto, y el texto que se ejecuta es el del archivo, que ya cubren los tests del script. El coste es un `--settings` de unos 15 KB.
- **Alternativa:** instalar una sola vez `~/.cache/claude-manager/hook-<sha256>.sh`. Queda como plan B si el JSON grande da problemas (S1).
- **Por qué `nc` y no `emacsclient`:** el remoto no necesita Emacs. A cambio dependemos del protocolo interno de `server.el` (Ley de Hyrum), así que un test de integración contra un servidor real fija el formato, incluido el espacio final.

### D6. Fin del proceso: código de salida y conexión perdida
- **Contrato de hospedaje:** se añade una operación, `claude-manager-host-exit-status (handle)`, que devuelve el código de salida, o nil mientras el proceso vive. El backend de `claude-code.el` lo guarda en el sentinel, y el backend falso también lo implementa.
- **Detección:** si la sesión es remota y ssh salió con 255, `core` marca la sesión como `:lost-connection t`, solo en memoria. El panel muestra entonces «MUERTA (conexión)», aunque el estado siga siendo `dead`: el orden y la máquina de estados no cambian.
- **Tiempo:** `ServerAliveInterval=15` y `ServerAliveCountMax=3` detectan el corte en unos 45 s, dentro de los 60 s que pide la spec.
- **Retomar:** el preflight se niega si `pgrep` encuentra un `claude` vivo de esa conversación. Ocurre porque `ClientAliveInterval 0` puede dejar huérfano al proceso remoto.
- **Terminar:** `claude-code--kill-buffer` mata el ssh local; sshd cierra el pty y `claude` recibe SIGHUP. Hay que confirmarlo (S4).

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
El remoto no tiene la terminfo de eat. El comando remoto fija `TERM` según el resultado del spike S2. Por defecto será `xterm-256color` y `COLORTERM=truecolor`, y quedará configurable con `claude-manager-remote-term`.

### D10. Tests
- **`test/bin/ssh-stub`.** El backend lo usa a través de `claude-manager-ssh-program`. El stub:
  - interpreta `-R S:L`, crea S como symlink a L y lo borra al salir;
  - ignora `-o`, `-tt`, `-p` y `-l`;
  - ejecuta el comando remoto con `sh -c` en un HOME temporal, que hace de «remoto»;
  - simula el preflight con un PATH controlado y deja forzar el código 255.
- **El `claude` remoto** es `test/bin/claude-pipeline-stub`. Ejecuta el comando de hook real (el script incrustado con `--nc`) y requiere `netcat-openbsd` en `manifest.scm`.
- **Suite de contrato de hospedaje** contra el backend con `:program ssh-stub`.
- **Unitarios:** quoting (espacios, `'`, `$`, comillas dobles, saltos de línea, UTF-8), parseo TRAMP y rechazos, el analizador de la salida del preflight y la marca «MUERTA (conexión)».
- **Tests del protocolo con `nc`:** entrega correcta, y que un mensaje sin el espacio final se descarte. Este último documenta la Ley de Hyrum.
- **Test `:ssh` contra `ssh localhost`**, desactivado por defecto: se activa con `CLAUDE_MANAGER_TEST_SSH_HOST`.

## Risks / Trade-offs

- [Versiones distintas de `claude` (remoto 2.1.332, local 2.1.346): puede no conocer algún evento de hook (`Interrupt`, `StopFailure`, `PermissionRequest`) y rechazar el `--settings`] → Spike S1 antes de construir. Si lo rechaza, el preflight registra `claude --version` y los eventos se filtran por versión.
- [El protocolo de `server.el` es interno] → Test de integración que fija el formato. Si cambia, el síntoma es que no llegan eventos remotos, no un fallo de Emacs.
- [Un `claude` huérfano tras un corte puede seguir escribiendo el transcript] → Comprobación con `pgrep` al retomar (D6). No se mata automáticamente.
- [Variantes de `nc`: GNU netcat no tiene `-U` y el de Apple no tiene `-N`] → El preflight comprueba `-U`, y el diseño no depende de `-N` (S6).
- [El preflight bloquea Emacs hasta 10 s si el host no responde] → Solo ocurre en una acción del usuario, con tope y mensaje. La spec lo acota a 10 s.
- [El `--settings` con el script incrustado mide unos 15 KB y se ve en `ps` y en `/hooks`] → Es aceptable. El plan B es el script instalado con el hash en el nombre (D5).
- [El `trap` impide usar `exec`: hay un `sh` intermedio entre sshd y `claude`] → Las señales del pty llegan a todo el grupo de procesos de primer plano. Se verifica en S4.
- [El nombre del buffer muestra el directorio local] → Es cosmético. Se puede ajustar más adelante con `claude-code--buffer-name` si molesta.

## Migration Plan

No hay migración: el formato del registro no cambia y las sesiones locales siguen igual. Para revertir basta con quitar el módulo y el camino remoto. Las entradas remotas ya guardadas quedarían como sesiones MUERTAS que no se pueden retomar y que se pueden olvidar con `x`.

## Open Questions

- Si el nombre del buffer de una sesión remota debe incluir el host. Es cosmético y no afecta a la spec.
- El valor final de `TERM` (S2).
