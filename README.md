# claude-manager

Panel al estilo magit que lista las sesiones de Claude Code lanzadas desde
Emacs, ordenadas por cuánto necesitan tu atención. Con varias sesiones abiertas
ves de un vistazo cuál espera un permiso, cuál terminó y cuál sigue trabajando.

Claude Code corre sin modificar en una terminal dentro de Emacs (con
`eat`), con tu propia cuenta. También puede correr en otro host por
SSH (ver [Sesiones remotas](#sesiones-remotas)).

![Panel con sesiones en distintos estados](docs/screenshots/panel.png)

Con `?` se abre el menú de comandos:

![Menú de comandos del panel](docs/screenshots/dispatch.png)

Las capturas usan sesiones de ejemplo; se regeneran con
`docs/screenshots/render.el` (ver el comentario al inicio del archivo).

## Estados

El panel ordena las filas de más a menos urgente:

| Estado       | Significado                                                              |
|--------------|--------------------------------------------------------------------------|
| `PERMISO`    | Claude está bloqueado esperando que apruebes o rechaces un permiso.      |
| `TERMINÓ`    | Claude terminó su turno y no has visto la sesión todavía.                |
| `TRABAJANDO` | Claude está procesando un prompt o ejecutando herramientas.              |
| `ESPERA`     | Sesión viva, sin nada pendiente (por ejemplo, ya viste que terminó).     |
| `MUERTA`     | El proceso de `claude` ya no existe. Se puede retomar.                   |

En una sesión remota, `MUERTA (conexión)` indica que murió por una conexión
SSH perdida y no porque Claude saliera (ver [Sesiones remotas](#sesiones-remotas)).

### Operaciones en curso

Crear, retomar y terminar una sesión remota, y retomar una sesión local, no
bloquean Emacs: el comando vuelve al instante y la fila muestra el paso de la operación en lugar del
estado.

| Paso         | Significado                                                              |
|--------------|--------------------------------------------------------------------------|
| `INICIANDO`  | Se está creando la sesión.                                               |
| `RETOMANDO`  | Se está retomando la conversación (en una sesión local, incluye consultar `claude agents`). |
| `DETENIENDO` | Al retomar, se detiene la sesión en segundo plano (y se espera a que desaparezca) o el proceso huérfano, ya confirmado. |
| `CONFIRMAR`  | La operación está en pausa esperando tu respuesta (ver abajo).           |

El paso no es un estado y no se guarda en el registro: si Emacs se cierra a
mitad de una operación, la sesión sigue `MUERTA` y se puede retomar. Al crear,
la fila aparece al instante y desaparece si la creación falla.

Una operación en pausa se muestra en `CONFIRMAR` y su fila sube junto a
`PERMISO`. Se pausa cuando hace falta tu decisión: una conversación viva en una
sesión en segundo plano, un proceso huérfano en el host remoto o el llavero de
macOS bloqueado sin contraseña recordada. El minibuffer nunca se abre solo, para
no quitarte el foco mientras escribes en otro buffer: un mensaje en el área de
eco dice qué se pregunta (`«NOMBRE»: PREGUNTA Pulsa R en el panel para responder
o k para cancelar.`).

- `R` sobre la fila hace la pregunta y la operación sigue con tu respuesta.
- `k` la cancela con el mismo mensaje de rechazo que si respondieras que no. En
  la pausa del llavero de macOS, que no pregunta sí o no, termina con
  `No se desbloqueó el llavero de HOST`.
- Si no respondes, la pausa caduca a los 300 s y la operación se cancela con
  `La confirmación caducó; no se retomó la sesión`. El plazo es interno
  (`claude-manager-core--confirm-timeout`), no una opción de usuario.
- Con `claude-manager-resume-stop-running` en `t` o `nil` no hay pausa: se decide
  sin preguntar (ver [Persistencia y retomar](#persistencia-y-retomar)).

Solo hay una operación por sesión. Con una en curso, `R`, `x`, `r` y `t` sobre
la fila se rechazan con `Ya hay una operación en curso en esta sesión`
(`R` sobre una fila en `CONFIRMAR` es la excepción: responde la pausa). `k`
cancela la operación sin pedir confirmación (`Operación cancelada`); sobre una
sesión viva sin operación sigue pidiéndola. `RET` abre el buffer como siempre.

Un error que llega después de que el comando volvió se muestra en el área de eco
y queda en el tooltip del estado de la fila hasta la siguiente operación sobre
ella.

Cada fila muestra estado, nombre, tags, el tiempo desde el último cambio de
estado (`10s`, `5m`, `2h`, `3d`) y las columnas de [Columnas](#columnas). Pasar
a ver el buffer de una sesión en `TERMINÓ` la deja en `ESPERA`.

Una sesión pasa a `MUERTA` solo cuando el proceso termina. El evento
`SessionEnd` de Claude no cuenta: `/clear` (y posiblemente `/resume`) dentro
de una sesión mantienen la fila viva.

### Columnas

Además de estado, nombre, tags y tiempo, el panel muestra:

| Columna | Qué muestra                                                                 |
|---------|-----------------------------------------------------------------------------|
| `Herr.` | La última herramienta que Claude empezó a usar en el turno (o para la que pide permiso). Solo en `TRABAJANDO` y `PERMISO`; vacía en los demás estados y entre turnos. |
| `Sub`   | Cantidad de subagentes activos. Vacía cuando son cero.                      |
| `Ctx`   | Porcentaje de la ventana de contexto en uso (`NN%`), o `—` si no se conoce. |
| `WT`    | Worktrees de git del repo bajo `<repo>/.claude/worktrees/`: `<n> <tamaño>`. Vacía si no hay. Ver abajo. |
| `Host`  | El host de una sesión remota; `local` en las locales; `?` si no se entiende la ruta guardada. |

Las herramientas de los subagentes también aparecen en `Herr.`, porque es lo
que la sesión está haciendo en ese momento.

Los colores de las columnas se explican en [Colores](#colores).

`Ctx` es de mejor esfuerzo: se lee del transcript de Claude Code al terminar un
turno (`Stop`), a partir del último uso de tokens del hilo principal (entrada,
caché creada y caché leída; las entradas sintéticas que Claude escribe tras un
error de la API se saltan). Si no se puede leer, conserva el último valor
conocido. No se guarda en el registro, así que tras reiniciar Emacs muestra `—`
hasta el siguiente fin de turno. `Herr.` y `Sub` tampoco se guardan.

`WT` cuenta los worktrees de git registrados bajo `<repo>/.claude/worktrees/`
(donde Claude Code crea los suyos) que no están marcados como `prunable`, y
muestra `<n> <tamaño>`: la cantidad y el disco total que ocupan. El tamaño usa
base 1024 (`K`, `M`, `G`, `T`), con un decimal por debajo de 10 (`1.2G`) y
entero desde 10 (`340M`). El worktree principal y los que están en otras rutas
no cuentan.

- El valor es **del repo**, no de la sesión: todas las sesiones del mismo repo
  en el mismo host muestran lo mismo, así que sumar la columna cuenta de más.
- `*` al final (`3 1.2G*`) marca la sesión cuyo directorio está dentro de uno de
  esos worktrees.
- `?` al final (`2 1.2G?`) indica que el último cálculo falló o pasó de 30 s;
  se conserva el último valor. Sin valor previo, la celda es solo `?`.
- `…` aparece mientras se calcula por primera vez.
- Queda vacía si no hay worktrees, si el directorio no es un repo git, si la
  sesión está `MUERTA` o si aún no se ha calculado.

Se recalcula al terminar un turno (`Stop`), al terminar un subagente y al
terminar la sesión, como máximo una vez cada 60 s por repo; `g` fuerza el
cálculo. Es asíncrono y nunca bloquea Emacs. En sesiones remotas se calcula en
el host por SSH, sin TRAMP. Hace falta `git` 2.31 o superior y `du` en la
máquina donde está el repo; son opcionales: sin ellos, `WT` muestra `?`. No se
guarda en el registro, así que tras reiniciar Emacs queda vacía hasta el
siguiente cálculo.

El tamaño de la ventana no aparece en el transcript y cambia con el modelo, así
que se configura:

- `claude-manager-context-windows`: lista de pares `(REGEXP . TOKENS)`. Cada
  expresión se compara con el modelo pedido (`requestedModel`) y, si no hay, con
  el modelo; gana la primera coincidencia. Por defecto
  `(("\\[1m\\]" . 1000000))`.
- `claude-manager-context-window-default`: ventana si ninguna expresión
  coincide. Por defecto `200000`.

```elisp
(setopt claude-manager-context-windows
        '(("\\[1m\\]" . 1000000)))
(setopt claude-manager-context-window-default 200000)
```

Si la ventana configurada no es la real, el porcentaje engaña.

### Colores

Los colores del panel codifican **cuánta atención necesita cada sesión**, no el
tipo de dato:

- `PERMISO` va como error y en negrita; `TERMINÓ`, como éxito y en negrita. En
  esas dos filas el nombre también va en negrita.
- `TRABAJANDO` queda sin color, `ESPERA` atenuada y las filas `MUERTA`, atenuadas
  enteras. `MUERTA (conexión)` va como advertencia, porque hay que actuar.
- Los datos secundarios van atenuados y solo destacan al cruzar un umbral:
  - `Ctx` en advertencia desde 70 % y en error desde 90 %.
  - `Tiempo` en advertencia cuando una sesión en `PERMISO` o `TERMINÓ` lleva 5
    minutos o más sin atender.
  - `?` (en `WT` y en `Host`) en advertencia; `—`, `…` y `local` atenuados; la
    marca `*` de `WT` en negrita.

Los faces heredan de faces estándar de Emacs (`error`, `warning`, `success`,
`shadow`, `bold`, `font-lock-*`) y no fijan ningún color, así que siguen al tema
activo. El texto de las celdas no cambia: el estado, los valores y las marcas se
leen igual sin color, por ejemplo en `emacs -nw` sin colores.

Para personalizarlos: `M-x customize-group RET claude-manager-faces`,
`M-x customize-face` o `set-face-attribute`. Por ejemplo, para que `PERMISO`
se vea como advertencia en vez de error, sin fijar un color concreto:

```elisp
(set-face-attribute 'claude-manager-state-needs-permission nil
                    :inherit '(warning bold))
```

Los faces, todos del grupo `claude-manager-faces`:

| Face                                    | Hereda de                  | Colorea                          |
|-----------------------------------------|----------------------------|----------------------------------|
| `claude-manager-state-needs-permission` | `error`, `bold`            | estado `PERMISO`                 |
| `claude-manager-state-done`             | `success`, `bold`          | estado `TERMINÓ`                 |
| `claude-manager-state-working`          | `default`                  | estado `TRABAJANDO`              |
| `claude-manager-state-idle`             | `shadow`                   | estado `ESPERA`                  |
| `claude-manager-state-dead`             | `shadow`                   | estado `MUERTA`                  |
| `claude-manager-state-lost-connection`  | `warning`                  | estado `MUERTA (conexión)`       |
| `claude-manager-name-attention`         | `bold`                     | nombre en `PERMISO` y `TERMINÓ`  |
| `claude-manager-dead-row`               | `shadow`                   | todas las celdas de una `MUERTA` |
| `claude-manager-tags`                   | `font-lock-doc-face`       | `Tags`                           |
| `claude-manager-elapsed`                | `shadow`                   | `Tiempo`                         |
| `claude-manager-elapsed-overdue`        | `warning`                  | `Tiempo` en espera prolongada    |
| `claude-manager-tool`                   | `font-lock-function-name-face` | `Herr.`                      |
| `claude-manager-tool-permission`        | `error`                    | `Herr.` en `PERMISO`             |
| `claude-manager-context-high`           | `warning`                  | `Ctx` desde el umbral bajo       |
| `claude-manager-context-critical`       | `error`                    | `Ctx` desde el umbral alto       |
| `claude-manager-host-local`             | `shadow`                   | `local`                          |
| `claude-manager-host-remote`            | `font-lock-constant-face`  | host remoto                      |
| `claude-manager-worktree-inside`        | `bold`                     | la marca `*` de `WT`             |
| `claude-manager-unknown`                | `warning`                  | `?` de `WT` y de `Host`          |
| `claude-manager-empty`                  | `shadow`                   | `—`, `…` y celdas vacías         |

`Sub` y el valor de `WT` van sin face.

Dos opciones fijan cuándo algo destaca. Se leen en cada refresco, así que un
cambio con `setopt` se ve en el siguiente tick:

- `claude-manager-panel-context-thresholds`: par `(BAJO . ALTO)` de enteros, el
  porcentaje de `Ctx` desde el que pasa a advertencia y a error. Por defecto
  `(70 . 90)`.
- `claude-manager-panel-attention-delay`: segundos que una sesión en `PERMISO` o
  `TERMINÓ` espera antes de que `Tiempo` pase a advertencia. Por defecto `300`.

```elisp
(setopt claude-manager-panel-context-thresholds '(50 . 80))
(setopt claude-manager-panel-attention-delay 600)
```

Al pasar el puntero sobre las celdas `Estado`, `Ctx` y `WT` aparece un tooltip
que explica su valor (por ejemplo, el porcentaje de contexto usado, o que el
último cálculo de `WT` falló).

## Requisitos

- Emacs 31.1 o superior.
- `eat` (terminal en la que corre `claude`) y `transient` (menú `?`). No hace
  falta ningún otro paquete de Emacs.
- `jq`, `timeout` y `nc` con soporte de sockets Unix (`-U`, por ejemplo
  `netcat-openbsd`), que usa el script de hooks. Un GNU netcat sin `-U` no
  sirve. `emacsclient` y `base64` ya no hacen falta.
- La CLI `claude`, con sesión iniciada con tu propia cuenta. Funciona con la
  suscripción; no hace falta una clave de API.

Para sesiones remotas, los requisitos del host remoto están en
[Sesiones remotas](#sesiones-remotas); `ssh` (`claude-manager-ssh-program`) es
local.

Antes de crear o retomar una sesión local se comprueba que `claude`, `jq`,
`timeout` y `nc` (con `-U`) estén en `exec-path`. Si falta alguno, se rechaza la
acción con un error que nombra los que faltan y no se lanza nada.

## Instalación

### Con Guix

Para desarrollo o para probarlo sin instalar nada, el `manifest.scm` del
repositorio reúne Emacs, `eat`, `transient`, `jq`, `git`, `coreutils` (`timeout`) y
`netcat-openbsd` (`nc -U`). También incluye `openssh`, que solo usan los tests de
sesiones remotas:

```sh
guix shell -m manifest.scm
```

Dentro de ese entorno, carga el paquete desde el repositorio:

```sh
emacs -Q -L . --eval "(require 'claude-manager)"
```

### Con `package-vc-install`

`eat` y `transient` se instalan solos como dependencias (vienen de
NonGNU ELPA y ELPA):

```elisp
(package-vc-install "https://github.com/horellana/emacs-claude-manager")
```

Después:

```elisp
(require 'claude-manager)
```

### Cambio incompatible: backend propio en lugar de `claude-code.el`

Antes las sesiones corrían a través de `claude-code.el`; ahora el paquete tiene
su propia terminal sobre `eat` y `claude-code.el` ya no se usa ni se necesita.
Si lo tenías instalado solo para esto, puedes quitarlo. En los buffers de las
sesiones ya no aplican:

- Los comandos de `claude-code.el` (enviar región o archivo, su menú
  `transient`, sus atajos de teclado).
- La cara `claude-code-repl-face`.

Los buffers se llaman `*claude-manager:<dir>* <nombre>` en local y
`*claude-manager:<host>:<dir>* <nombre>` en remoto (el host sin usuario ni
puerto), donde `<nombre>` es el nombre de la sesión (ver [Nombres](#nombres)).
Sin nombre manual ni título, el buffer es solo `*claude-manager:<dir>*`. Si ya
existe uno con ese nombre, Emacs añade un sufijo como `<2>`. Una sesión que
terminó sola conserva su buffer, así que al retomarla el nuevo buffer puede
llevar sufijo.

Teclas propias del buffer de una sesión; las demás llegan a Claude Code como en
una terminal:

| Tecla   | Acción                                                         |
|---------|----------------------------------------------------------------|
| `S-RET` | Inserta un salto de línea en el input de Claude, sin enviarlo  |
| `C-g`   | Envía Esc a Claude (interrumpe el turno)                       |

Para quien empaqueta (por ejemplo, un paquete de Guix): quitar
`emacs-claude-code-pinned` de las entradas; `Package-Requires` es ahora
`emacs`, `transient` y `eat`.

Si configuraste tu propia `claude-manager-default-backend-function`, ahora
también recibe `:label` (el `<host>:<directorio>` de las sesiones remotas)
además de `:program`.

## Uso

`M-x claude-manager` abre el panel (`*claude-manager*`).

| Tecla | Acción                                                                  |
|-------|-------------------------------------------------------------------------|
| `RET` | Abrir el buffer de la sesión de la fila                                 |
| `c`   | Crear una sesión en un directorio que eliges                            |
| `r`   | Renombrar (texto vacío borra el nombre manual)                          |
| `t`   | Editar los tags                                                         |
| `k`   | Terminar el proceso (pide confirmación) o cancelar la operación en curso |
| `x`   | Olvidar una sesión muerta (pide confirmación)                           |
| `R`   | Retomar una sesión muerta, o responder una fila en `CONFIRMAR`          |
| `g`   | Refrescar                                                               |
| `n` / `p` | Fila siguiente / anterior                                           |
| `?`   | Menú con todos los comandos                                             |

### Nombres

El nombre que se muestra sale, por prioridad, de:

1. El que pones a mano con `r`. Nunca se sobrescribe.
2. El título que genera Claude Code para la conversación.
3. El nombre de la carpeta de la sesión.

El título se toma del título de terminal que Claude Code emite, al procesar la
salida de la sesión (ver [Salida en reposo](#salida-en-reposo)) y sin lecturas
extra (también en sesiones por SSH). Se le quita la marca de
estado inicial (`✳`, `◑`…) y los caracteres de control y de dirección de texto
(bidi). El título de la entrada `ai-title` del transcript queda como respaldo.
Un título vacío o igual al anterior no cambia nada.

Claude Code fija el título al principio de la conversación y no lo actualiza si
después cambia el tema: para eso usa `r`. Si borras el nombre manual (texto
vacío en `r`), vuelve el título generado, que se conserva aunque haya nombre
manual.

#### Nombre del buffer

El buffer de la sesión sigue a su nombre: se renombra cuando cambia (título
nuevo, `r`, borrar el nombre manual, iniciar o retomar la sesión), sin afectar
al proceso de Claude Code. Así `C-x b` o ibuffer distinguen las sesiones, p. ej.
`*claude-manager:mac:synapse-platform* Lentitud del CI en synapse`. Si lo
renombras a mano con `M-x rename-buffer`, el siguiente cambio de nombre de la
sesión lo sobrescribe.

![Buffers de sesiones en ibuffer, con el título de cada una](docs/screenshots/buffers.png)

El nombre se recorta con `…` a `claude-manager-buffer-name-max-length`
caracteres (por defecto 60, sin contar el prefijo):

```elisp
(setopt claude-manager-buffer-name-max-length 40)
```

El prefijo `*claude-manager:<lugar>*` se conserva al principio, así que una
regexp de `display-buffer-alist` sobre ese prefijo (p. ej.
`"\\*claude-manager:cv-maker\\*"`) sigue funcionando; una que coincida
exactamente con el nombre completo anterior (con `$` al final) ya no.

### Tags

Al crear la sesión se calculan una sola vez: el nombre de la raíz del proyecto
(`project.el`) y, si la sesión se lanzó en una subcarpeta, el nombre de esa
subcarpeta. Sin proyecto, solo el nombre de la carpeta. Los editas con `t`.

### Persistencia y retomar

Nombre, tags y datos de cada sesión se guardan en
`claude-manager/sessions.eld` dentro de tu directorio de usuario de Emacs
(variable `claude-manager-registry-file`). El estado no se guarda: al reiniciar
Emacs todas las sesiones aparecen como `MUERTA`. Con `R` se relanza la
conversación (`claude --resume`) conservando nombre y tags. Con `x` se elimina
una sesión muerta del panel y del archivo.

Si la conversación sigue viva en una sesión en segundo plano de Claude Code
(local o en el host remoto), al pulsar `R` la fila pasa a `CONFIRMAR` y, al
pulsar `R` otra vez sobre ella, se pregunta `La conversación sigue en
segundo plano (ID)[ en HOST]. ¿Detenerla y retomarla aquí? `. Si aceptas, se
detiene con `claude stop` y se retoma en Emacs. Si la rechazas, no se lanza
nada y el mensaje indica cómo abrirla a mano: `La conversación sigue en segundo
plano[ en HOST]: ábrela con «claude attach ID»`. Si la sesión no se detiene en
10 s, tampoco se lanza nada y se avisa con `No se pudo detener la sesión en
segundo plano ID[ en HOST]`. Si tu `claude` no admite `claude agents`, se retoma
sin esa comprobación.

La bifurcación que `/fork` deja corriendo en segundo plano no cambia la fila: ni
su estado, ni su título, ni la conversación que retoma `R`, que sigue siendo la
original. Tampoco si la abres dentro de esa terminal desde la vista de agentes.
Lo mismo vale para un agente lanzado desde la vista de agentes (`←`): no cambia
el estado ni la conversación, tampoco si lo abres dentro de su terminal, porque
la fila representa la sesión con la que se creó. El nombre automático sí sigue a
la terminal: mientras tengas abierta la vista de agentes, o un agente en ella, la
fila puede mostrar su título. Al volver a la sesión se recupera.
Un `/clear` o volver de la vista de agentes (`←`) a la misma sesión sí
actualizan la conversación guardada.

`/background` pasa la conversación a una nueva, con otro id. Al retomar, el
panel la sigue: si aún está en segundo plano, ofrece detenerla como arriba y la
abre con lo que se hizo allí; si ya terminó, la abre sin preguntar. Una vez
abierta, la sesión queda asociada a la nueva. Si en la copia todavía no hubo
ningún turno, se retoma la anterior, porque Claude Code no puede retomar una
conversación vacía. También se retoma la anterior si seguiste trabajando en
ella después de pasarla a segundo plano. Para esto se lee una entrada interna
del transcript de Claude Code, como mejor esfuerzo: si falta, se retoma la
conversación guardada.

La opción `claude-manager-resume-stop-running` (grupo `claude-manager`, con
`M-x customize-option`) decide qué hacer con una conversación en segundo plano,
y también con el proceso que sigue vivo en el host remoto:

- `ask` (por defecto): la operación se pausa en `CONFIRMAR` y pregunta cuando
  pulsas `R` sobre la fila, como se describe arriba.
- `t`: detiene sin preguntar. Si no se detiene, no se lanza nada y sale el
  mismo error que al aceptar la pregunta: `No se pudo detener la sesión en
  segundo plano ID[ en HOST]` para la sesión en segundo plano, o `No se pudo
  terminar la conversación activa en HOST` para el proceso del host remoto.
- `nil`: nunca detiene y muestra el mensaje de rechazo, sin pausar.

```elisp
(setopt claude-manager-resume-stop-running t)
```

Si el archivo está corrupto o es de una versión desconocida, el panel arranca
vacío, avisa y mueve el archivo a `sessions.eld.bad-<fecha>` sin modificarlo.

Si el archivo no se puede leer (por ejemplo, por permisos), el panel también
arranca vacío y avisa con la causa, pero no mueve el archivo. Mientras no se
pueda leer, no se guarda nada: las sesiones viven solo en memoria, para no
sobrescribir tu registro con uno vacío. Arreglar el permiso no basta: el
registro se vuelve a leer recién al reiniciar Emacs.

### Velocidad de la rueda

En las sesiones a pantalla completa, locales y remotas, cada muesca de la rueda
del ratón avanza `claude-manager-scroll-speed` líneas (por defecto 3; Claude
Code por sí solo avanza 1):

```elisp
(setopt claude-manager-scroll-speed 5)
```

Se aplica al crear o retomar una sesión; las vivas conservan la suya. Viaja en
el `--settings` de cada sesión como `CLAUDE_CODE_SCROLL_SPEED`, así que pisa el
valor que ya tengas para esa variable. Con `nil` no se pasa nada y vale tu
configuración de Claude Code. Un valor que no sea un entero positivo cuenta como
`nil`.

### Salida en reposo

Para usar menos CPU, mientras no tecleas, pegas, haces clic ni usas la rueda en una sesión,
local o remota, su salida se muestra como mucho una vez cada
`claude-manager-idle-output-interval` segundos (por defecto 0.2). Con cada
entrada vuelve a mostrarse en el acto, hasta un segundo después de la última.
Lo que notarás: cuando solo miras, el texto de Claude avanza a pequeños saltos.

Para cambiar el intervalo:

```elisp
(setopt claude-manager-idle-output-interval 0.1)
```

Para desactivarlo y mostrar siempre todo en el acto:

```elisp
(setopt claude-manager-idle-output-interval nil)
```

El cambio vale también para las sesiones ya abiertas. Un valor que no sea un
número cuenta como `nil`. Si Claude Code pide seguir el ratón, moverlo sobre la
sesión también cuenta como entrada.

## Sesiones remotas

Con un directorio `/ssh:host:/ruta` en lugar de uno local, `claude` corre en
ese host por SSH y se ve en una terminal `eat` de tu Emacs. El host remoto no
necesita Emacs ni `emacsclient`: los eventos de los hooks vuelven por un socket
Unix que `ssh -R` reenvía hasta el canal de eventos privado de tu Emacs (ver
[Seguridad del canal de eventos](#seguridad-del-canal-de-eventos)), y solo existe mientras vive la sesión. El panel las muestra junto a las locales, con los
mismos estados y el mismo orden.

### Requisitos del host remoto

- `claude`, con sesión iniciada con tu cuenta en ese host.
- `jq`, `timeout` y `nc` con soporte de sockets Unix (`-U`). Un GNU
  netcat sin `-U` no sirve; el `nc` de macOS sí.
- Una shell POSIX (`sh`).
- Opcionales, para la columna `WT`: `git` 2.31 o superior y `du`. Sin ellos,
  `WT` muestra `?`.
- En macOS, también `security`.
- Acceso por SSH sin preguntas (llaves o agente): las conexiones usan
  `BatchMode=yes`, así que no pueden pedir contraseña de SSH.

Los programas se buscan con la shell de login del usuario remoto, así que no
hace falta que estén en el `PATH` de un `ssh host comando` normal (por ejemplo,
`claude` en `/opt/homebrew/bin` de un Mac).

### Uso

Con `c` elige un directorio TRAMP `ssh`; con `R`, `k` y `x` retomas, terminas y
olvidas como en una sesión local:

```
/ssh:mac:/Users/hector/proyecto
/ssh:hector@mac#2222:/Users/hector/proyecto
```

El formato es `/ssh:[usuario@]host[#puerto]:/ruta`. El host puede ser un alias
de `~/.ssh/config`, con su `HostName`, `User`, `Port` o llaves. Un directorio
con espacios, comillas o `$` en el nombre funciona igual.

Solo se admite el método `ssh` directo. No se admiten rutas con varios saltos
(`/ssh:a|ssh:b:/x`) ni otros métodos (`sudo`, `docker`, etc.): se rechazan con
un error, sin lanzar nada. El programa que se ejecuta es `claude-manager-ssh-program`
(por defecto `"ssh"`).

Los tags salen de la raíz del repositorio git del directorio remoto, con la
misma regla que en local; fuera de un repositorio, solo el nombre del
directorio. El nombre de la sesión sigue la misma prioridad que en local, y el
título que genera Claude llega por el título de terminal (sin lecturas extra) y,
como respaldo, se lee del transcript remoto por SSH, como mejor esfuerzo y sin
bloquear Emacs.

La terminal remota usa `TERM=xterm-256color`, porque el host no tiene la
terminfo de `eat`. Se cambia con `claude-manager-remote-term`.

### Comprobación previa

Antes de crear o retomar una sesión remota se hace una sola llamada `ssh`
asíncrona, con un tope de 10 s, que comprueba que el host responde, que el
directorio existe, que están los programas de arriba y que `claude` tiene la
sesión iniciada. Si algo falla, el error nombra el host y lo que falta, y no se
lanza nada y no queda ninguna fila nueva. Mientras dura, Emacs sigue libre y la
fila muestra el paso de la operación (ver
[Operaciones en curso](#operaciones-en-curso)); abrir el panel, cargar el
registro y recibir eventos nunca tocan la red.

### Llavero de macOS

En macOS, `claude` guarda sus credenciales en el llavero, que por SSH puede
estar bloqueado. Si el Mac tiene una sesión gráfica abierta, el llavero ya está
desbloqueado y no se pide nada. Si no (por ejemplo, tras reiniciar sin entrar
en el escritorio), la operación se pausa en `CONFIRMAR`; con `R` sobre la fila
Emacs pide en el minibuffer la contraseña de inicio de
sesión del Mac, sin mostrarla, y la comprueba antes de lanzar nada: si es
incorrecta, hay un error que nombra el host y no se crea la sesión. Solo se
guarda en memoria si `password-cache` no es nil, y entonces durante
`password-cache-expiry`; con `password-cache` en nil se pide cada vez. Nunca se
escribe en disco, no aparece en los argumentos de ningún proceso ni en la
terminal.

### Pérdida de conexión y retomar

SSH avisa de un corte en unos 45 s (`ServerAliveInterval`); la sesión pasa
entonces a `MUERTA (conexión)`, que se distingue de la salida normal de Claude
(`MUERTA`). Con `R` se retoma la conversación en el mismo host y directorio,
conservando nombre y tags.

Si tras el corte el `claude` remoto sigue vivo (`sshd` puede tardar en notarlo),
`R` deja la fila en `CONFIRMAR` y, con otra `R`, pregunta si terminar ese
proceso. Si respondes que no, no se lanza un
segundo proceso y la sesión sigue `MUERTA`; si respondes que sí, se le manda
TERM, se espera hasta 10 s y solo entonces se relanza. Si no termina, hay un
error y la sesión sigue `MUERTA`.

Con `k` se termina la sesión; el proceso remoto y su socket desaparecen en unos
segundos. Si retomas con `R` justo después de `k`, el proceso remoto puede
tardar en terminar: durante unos 12 s tras la `k`, `R` vuelve a comprobar el
host una vez por segundo antes de preguntar si terminar la conversación que
siga activa; mientras tanto la fila muestra `RETOMANDO` y Emacs sigue libre.

### Seguridad

Mientras vive una sesión remota, el socket reenviado con `ssh -R` es el del
canal de eventos de este Emacs (no el servidor de Emacs, que ya no se usa), en
`~/.cache/claude-manager` del host remoto. Ese canal solo acepta mensajes JSON de
una línea y nunca evalúa nada: un proceso del host remoto que lo alcance no
puede ejecutar código en tu Emacs. Lo que sí puede, igual que en local, es
enviar eventos falsos (ver [Seguridad del canal de eventos](#seguridad-del-canal-de-eventos)).

### Configuración de Claude en el remoto

Tu `~/.claude/settings.json` no se modifica nunca, ni en local ni en el host
remoto: los hooks viajan en un `--settings` de esa sesión, con el script
incrustado, así que no se instala nada en el remoto. Solo existen allí el
directorio `~/.cache/claude-manager` (0700) y los sockets de las sesiones vivas.
Un `claude` lanzado a mano en el host no aparece en el panel.

### Limitaciones de las sesiones remotas

- Sin multi-hop ni métodos distintos de `ssh` (ver arriba).
- Sin persistencia tras un corte: la sesión remota vive y muere con su conexión
  SSH. No hay `tmux` ni `dtach`; `R` retoma la conversación, no el proceso.

## Cómo funciona

Al lanzar cada sesión se pasa a `claude` un `--settings` con hooks propios de
esa sesión. Cada hook ejecuta `bin/claude-manager-hook`, que recorta el
payload con `jq -c` hasta dejar un mensaje JSON de una línea y lo envía con
`timeout 60 nc -U SOCKET` al canal de eventos de este Emacs. El envío corre
desacoplado y no espera respuesta, así que Claude nunca espera a Emacs. El canal
valida la línea, la encola y el trabajo se difiere con timers, de modo que
recibir eventos no bloquea Emacs. El estado se deduce de esos eventos y de la
muerte del proceso, no de interpretar el texto de la terminal.

Las rutas absolutas de `jq`, `timeout` y `nc` que Emacs
encontró se pasan al script, que usa exactamente esos binarios aunque el `PATH`
de Claude sea distinto. Si una de esas rutas desaparece después (por ejemplo,
con `guix gc` de una ruta que no está en un perfil), esa sesión deja de
actualizarse: el script no recurre al `PATH`.

La columna de tiempo se actualiza cada segundo mientras el panel está visible,
también cuando lo muestras con `C-x b`.

Tu `~/.claude/settings.json` no se modifica nunca. Como los hooks viajan solo
en las sesiones lanzadas por el paquete, las sesiones de otras terminales ni
siquiera llaman a Emacs, y tampoco aparecen en el panel.

### Seguridad del canal de eventos

Los eventos llegan por un socket Unix propio de este Emacs, no por el servidor
de Emacs (`server.el`), que ya no se arranca ni se necesita:

- El socket vive en `$XDG_RUNTIME_DIR/claude-manager/<16 hex>.sock` (o en
  `/tmp/claude-manager-<uid>/` si no hay `XDG_RUNTIME_DIR`). El directorio es
  0700, el socket 0600 y el nombre es aleatorio por instancia de Emacs. Se abre
  al crear la primera sesión y se cierra al salir de Emacs.
- Solo acepta mensajes JSON de una línea (versión 1, tope de 16 KiB con el
  salto de línea) y **nunca evalúa** lo que recibe. Lo que no cumple el formato
  se descarta en silencio. El `session_id` se valida como UUID antes de
  guardarlo.
- La contraseña del llavero de macOS se entrega una sola vez por nonce.

Riesgo aceptado: cualquier proceso de tu mismo usuario, incluido el propio
agente (ve la ruta del socket en su `--settings`), puede enviar eventos falsos
de una sesión cuyo identificador conozca. El efecto se limita al estado, el
orden y el título que muestra el panel; no ejecuta código ni cambia la
conversación que retoma `R`.

## Actualizar desde una versión anterior

Sin versión de transición. Las sesiones, locales o remotas, que sigan corriendo
mientras actualizas o recargas el paquete usan el script de hooks anterior
(`emacsclient`). Ese script ya no llega a ningún servidor, así que dejan de
reportar su estado por completo. `R` rechaza una sesión que sigue viva: termínala
con `k` y luego retómala con `R`.

Desde que existe `claude-manager-scroll-speed`, las sesiones nuevas y retomadas
avanzan 3 líneas por muesca de la rueda en vez de 1. Para volver a lo que tengas
configurado en Claude Code, ponla en `nil` (ver
[Velocidad de la rueda](#velocidad-de-la-rueda)).

En las sesiones remotas abiertas antes de que se ignoraran las bifurcaciones,
`/fork` todavía puede cambiar la fila. Reinicia Emacs para que cargue el hook
nuevo y retómalas con `R`. Una fila que una bifurcación ya cambió se queda así:
`R` abre la bifurcación. Todo esto vale también para los agentes lanzados desde
la vista de agentes: las sesiones remotas de antes necesitan el hook nuevo, y una
fila que un agente ya cambió, local o remota, sigue abriendo el agente.

Las sesiones abiertas antes de que existiera `claude-manager-idle-output-interval`
siguen mostrando cada salida en el acto hasta que las retomas: termínalas con `k`
y retómalas con `R` (ver [Salida en reposo](#salida-en-reposo)).

## Limitaciones

- Solo se muestran sesiones lanzadas desde Emacs con este paquete (no tmux ni
  otras terminales). Las sesiones remotas tienen además sus propias
  limitaciones (ver [Sesiones remotas](#sesiones-remotas)).
- El título automático depende de formatos internos y no documentados de Claude
  Code (el título de terminal y la entrada `ai-title` del transcript). Es mejor
  esfuerzo: si fallan, se usa el nombre de la carpeta. El título se fija al
  principio de la conversación y no sigue los cambios de tema; usa `r`.
- Reconocer una bifurcación de `/fork` o un agente lanzado desde la vista de
  agentes depende de un archivo interno de Claude Code. Si cambia el campo de
  las bifurcaciones o uno de los dos de los agentes, esos eventos pueden volver
  a cambiar la fila. Si cambiaran a la vez los dos de los agentes, la fila
  podría dejar de actualizarse tras `←`; se arregla terminando la sesión con `k`
  y retomándola con `R`.
- Las sesiones lanzadas antes de actualizar no reportan estado hasta que se
  terminan con `k` y se retoman con `R` (ver
  [Actualizar desde una versión anterior](#actualizar-desde-una-versión-anterior)).
- Un evento que espera más de 60 s a que un Emacs ocupado lo atienda se pierde.
  El siguiente evento corrige el estado.
- Dos eventos muy seguidos pueden llegar desordenados, porque cada uno viaja en
  su propio `nc` desacoplado. Por ejemplo, un `PostToolUse` tardío
  tras `Stop` dejaría la fila en `TRABAJANDO` hasta el siguiente evento.
- Tras `/clear`, si Emacs muere antes del siguiente prompt, `R` retoma la
  conversación anterior.
- No hay notificaciones (sonido, escritorio) cuando una sesión cambia de estado.
- Varios Emacs compartiendo el mismo registro no están soportados: gana el
  último que escribe.

## Desarrollo

```sh
guix shell --pure -m manifest.scm -- make -j4 test    # todo salvo benchmarks, en paralelo
guix shell --pure -m manifest.scm -- make test-serial # lo mismo en un solo Emacs (para depurar)
guix shell --pure -m manifest.scm -- make test-unit   # sin integración, lentos ni bench
guix shell --pure -m manifest.scm -- make test-bench  # solo mediciones
guix shell --pure -m manifest.scm -- make compile     # byte-compile con warnings como error
```

`make test` lanza un Emacs por archivo `test/*-test.el`; con `-jN` corren en
paralelo. Cada archivo escribe su log en `test/.logs/<archivo>.log` y al final
se unen en `test/.logs/all.log`. Si un archivo falla, los demás se ejecutan
igual y `make test` termina con error al final. `make test-serial` es la
ejecución antigua, todos los tests en un solo proceso.

Los tests nunca ejecutan el `claude` real: usan un backend falso y un `claude`
de mentira, así que no consumen la suscripción. Las sesiones remotas se prueban
con un `ssh` de mentira (`test/bin/ssh-stub`), que necesita `netcat-openbsd` y
`openssh`, ya incluidos en `manifest.scm`.

Hay además un test opcional contra un host SSH real, que comprueba la
comprobación previa y la entrega de eventos por el socket reenviado (sin lanzar
`claude`). Se omite salvo que definas `CLAUDE_MANAGER_TEST_SSH_HOST`; el host
debe aceptar `ssh -o BatchMode=yes` con tus llaves y tener los programas
remotos:

```sh
CLAUDE_MANAGER_TEST_SSH_HOST=mac guix shell --pure -m manifest.scm -- make test
```

### Escribir tests

- `:slow` marca solo los cinco tests que miden un timeout real de producción
  (retomar, script de parada, limpieza remota, comprobación previa y título
  remoto). El resto usa valores cortos con `let`: las variables de tiempo son
  `defvar` internas que los tests acortan así. Un test comprueba las relaciones
  entre los valores por defecto, así que no cambies uno sin pasar por él.
- `claude-manager-test-with-clock` instala un reloj falso y también una cola de
  timers falsa. Los timers de un solo disparo de producción deben pasar por
  `claude-manager-run-at`, `claude-manager-cancel-timer` y
  `claude-manager-timer-pending-p`. Los tests avanzan el tiempo con
  `claude-manager-test-advance-clock`. `claude-manager-test-with-real-timers`
  queda para los tests que miden un timeout real o un hueco de timers
  (`:slow`, `:ssh` y el de capacidad de respuesta del pipeline) y para los del
  propio macro.
- `claude-manager-create` y `claude-manager-resume` terminan por CALLBACK: un
  test que necesita la sesión lanzada usa `claude-manager-test-launched`, que
  espera la operación y falla si no acaba en `ok`. Un test estático rechaza
  usar el valor de retorno como sesión.
- Otro test estático prohíbe en producción las llamadas que bloquean Emacs
  (`sleep-for`, `sit-for`, `accept-process-output`, `call-process`,
  `process-file`, `shell-command`…) y los prompts del minibuffer fuera de los
  comandos del usuario.
- Un archivo de test no hace `require` de otro. El código compartido va en
  `test/*-helper.el`; un test lo comprueba.

### Rendimiento

El banco de `bench/` compara cuánto cuesta el paquete en dos versiones del
código: abre un Emacs PGTK en un compositor sin pantalla (`weston`), anima las
terminales con un programa falso y mide. Solo funciona en Linux.

Solo carga la terminal de las sesiones: no detecta regresiones en el panel, los
hooks ni los procesos auxiliares. De los eventos, el workflow semanal mide solo
su entrega.

```sh
guix shell --pure -m bench/manifest.scm -- make bench REF=origin/main
```

Compara tu árbol de trabajo, también lo que no está en un commit, contra `REF`
(por defecto `origin/main`). No abre ventanas en tu escritorio. La primera vez
Guix compila Emacs con `bench/pgtk-damage.patch` y tarda más de media hora.
Después, cada comparación con sus 6 rondas tarda unos 10 minutos. Conviene no
usar mucho la máquina mientras mide.

Para acortarla, a cambio de un resultado menos fiable, pasa opciones en
`BENCH_ARGS`: `--rounds N` (menos rondas) y `--scenario NOMBRE` (solo ese
escenario; se puede repetir):

```sh
guix shell --pure -m bench/manifest.scm -- \
  make bench BENCH_ARGS='--rounds 3 --scenario visible --scenario "4, 1 visible"'
```

#### Leer la tabla

| Escenario      | Qué mide                                                        |
|----------------|-----------------------------------------------------------------|
| `visible`      | CPU con una terminal visible, animada 20 veces por segundo      |
| `4, 1 visible` | CPU con cuatro terminales animadas y una a la vista             |
| `oculta 5000`  | CPU con una terminal oculta y 5000 líneas de historial          |
| `quieto`       | CPU con una terminal que no cambia                              |
| `eco reposo`   | Milisegundos hasta ver el eco de una tecla pulsada tras reposo  |
| `eco seguido`  | Lo mismo tecleando seguido                                      |

La CPU es la de Emacs, en porcentaje de un núcleo. En todos los escenarios,
más es peor: una `diferencia` positiva significa que tu árbol cuesta más.

- `base` y `nuevo`: la mediana de las rondas de `REF` y de tu árbol.
- `diferencia`: cada ronda mide las dos versiones; es la mediana de `nuevo`
  menos `base` de cada ronda.
- `mínimo` y `máximo`: la menor y la mayor diferencia de una ronda.
- `lecturas/s` y `dibujos/s`: cuántas veces por segundo Emacs leyó la salida de
  las terminales y `eat` las redibujó, en tu árbol. En los escenarios de eco no
  se miden.
- `resultado`: `empeora` si la diferencia llega al margen: 1 punto de CPU (0,5
  en `quieto`) o 1 ms de eco.

Los márgenes salen del ruido medido en CI. Un portátil es más ruidoso: antes de
creer un `empeora`, mira también `mínimo` y `máximo`. Los números de dos máquinas
no se comparan entre sí.

Un empeoramiento solo se marca en la tabla; `make bench` termina bien. Si falla
con `banco roto`, no se pudo medir (por ejemplo, el código no compila o hubo
demasiadas rondas inválidas): no dice nada sobre el rendimiento.

Otra cosa es `posible regresión` (`make` muestra `Error 4`): las rondas
inválidas fallaron solo en la versión nueva. Lo normal es que el código sea tan
lento que no se deja medir; no es un banco roto.

#### Buscar el commit de una regresión

```sh
guix shell --pure -m bench/manifest.scm -- make bench-bisect GOOD=abc1234 BAD=HEAD
```

`GOOD` es un commit sin la regresión y `BAD` (por defecto `HEAD`) un descendiente
suyo que la tiene. Solo mira commits, no los cambios sin commit. Trabaja en un
clon temporal, así que no toca tu repositorio. Admite `BENCH_ARGS='--rounds N'`.

Primero compara `GOOD` con `BAD` y elige el escenario que más empeoró. Luego usa
`git bisect` sobre los commits que cambian algún `.el` de la raíz, midiendo solo
ese escenario; con 20 commits son unos 5 pasos. Un commit es malo si pierde al
menos la mitad de lo que perdió `BAD`. En CI, buscar entre 7 commits tardó 6 min
20 s, unos 90 s por paso; con 20, contando la comprobación final, serían unos 9
minutos. En local hay que sumar la primera comparación completa: calcula unos 20
minutos en total (es una estimación). El resultado puede ser:

- **Commit culpable**: frente a su padre, la pérdida se confirma. Un merge tiene
  que confirmarla frente a todos sus padres.
- **Commit sospechoso**: la búsqueda llega a él, pero la comparación con su padre
  no lo confirma o no se pudo hacer. Mídelo otra vez antes de actuar.
- **Candidatos**: algunos commits no se pueden medir y queda una lista.
- **No concluyente**: ningún commit llega a perder la mitad; puede ser ruido.

También puede responder que no hay regresión, que las fuentes no cambian, que el
banco está roto o que la versión nueva no se puede medir (posible regresión).

#### Tests del banco

El CI de los pull requests no los ejecuta: córrelos al tocar `bench/`.
`make bench-test` tarda alrededor de minuto y medio.

```sh
guix shell --pure -m bench/manifest.scm -- make bench-test             # sin medir
guix shell --pure -m bench/manifest.scm -- make bench-test-integration # con weston y Emacs
```

### Integración continua

GitHub Actions (`.github/workflows/ci.yml`) corre en cada pull request a `dev`
y `main`, y a mano con `workflow_dispatch`. Hay un job por versión de Emacs
soportada; hoy solo `test (31.1)`, el mínimo de `Package-Requires`, con `eat`
y `transient` recientes de ELPA.

Emacs se instala con `purcell/setup-emacs`, las herramientas (`jq`,
`netcat-openbsd`, `openssh-client`, `bsdutils`, `perl`) con `apt` y `eat`
desde NonGNU ELPA. CI no usa Guix, así que sus dependencias pueden diverger de
`manifest.scm`.

Cada job comprueba que no corre como root y ejecuta `make compile`,
`make lint` y `make -j4 test`. Después, `.github/scripts/check-skips` lee
`test/.logs/all.log` y falla si algún test omitido no figura en
`.github/ci-allowed-skips`, o si un mismo nombre de test aparece dos veces. Hoy ese archivo permite
solo el test contra un host SSH real y T28 (coexistencia con `claude-code.el`),
que no pueden correr en CI.

Un job previo, `changes`, mira qué archivos cambia el PR con
`.github/scripts/ci-changes`. Si el PR solo toca `openspec/`, `test (31.1)`
salta todos sus pasos y termina en verde, sin correr la suite: el job sigue
existiendo para que el check obligatorio reporte. Cuando el PR toca
`openspec/`, el job `openspec` instala el CLI (`@fission-ai/openspec`, versión
fijada en el workflow) y corre `openspec validate --all --strict`. Cualquier
otro archivo, también `README.md` o el propio workflow, hace correr la suite;
`workflow_dispatch` corre siempre todo.

Para permitir una omisión nueva, añade el nombre exacto del test a
`.github/ci-allowed-skips` (uno por línea; se ignoran las líneas en blanco y las
que empiezan con `#`) y justifícala en el PR.

Para reproducirlo en local:

```sh
guix shell --pure -m manifest.scm -- make -j4 test \
  && .github/scripts/check-skips test/.logs/all.log .github/ci-allowed-skips
```

El nombre `test (31.1)` lo usa la protección de ramas: renombrar el job o
cambiar la matriz la rompe.

#### Rendimiento semanal

`.github/workflows/bench.yml` corre el [banco de rendimiento](#rendimiento) los
lunes sobre `main`, y a mano. No corre en los pull requests y no bloquea merges.
Publica la tabla y el resultado en el resumen de la ejecución. Sin regresión
tarda unos 10 minutos.

Compara con el commit de la última ejecución en `main` que terminó bien. Si
desde entonces no cambia ningún `.el` de la raíz, termina bien sin medir. Si hay
una regresión, busca el commit que la introdujo y falla. También falla si el
banco está roto o si la entrega de eventos tarda 50 ms o más en el p99.

Si falla, mira el resumen:

- **Hay una regresión**: arregla o revierte el commit que señala. La base no
  avanza, así que seguirá fallando hasta que se arregle. Cada ejecución busca un
  solo commit: si había varios, la siguiente señala otro.
- **Posible regresión: la versión nueva no se puede medir**: no busca el commit,
  porque los demás tampoco se podrían medir. Revisa el registro del job y los
  cambios en los `.el` desde la base, y arregla o revierte el que lo cause.
- **Banco roto**: no dice nada sobre el rendimiento; revisa el registro del job.
  Si se repite todas las semanas, puede que haya cambiado una función interna de
  `claude-manager-host-eat` que usa `bench/bench.el` y la base ya no se pueda
  medir: adapta el banco y fija una base nueva a mano (abajo).
- **Sin base previa** (la primera vez), **quieres aceptar un empeoramiento** o
  **fijar una base nueva**: lanza el workflow a mano en `main` con su commit
  actual como base. No mide
  nada, termina bien y ese commit pasa a ser la base:

  ```sh
  git fetch
  gh workflow run bench.yml --ref main -f base="$(git rev-parse origin/main)"
  ```

Cualquier ejecución manual en `main` que termine bien mueve la base, sea cual
sea la base que le hayas dado.

Antes de un paso delicado a producción, lánzalo sobre `dev` (también desde
Actions, «Run workflow»). No mueve la base:

```sh
git fetch
gh workflow run bench.yml --ref dev -f base="$(git merge-base origin/main origin/dev)"
```

GitHub desactiva los cron de un repositorio público tras 60 días sin actividad;
se reactivan a mano en la pestaña Actions.

## Prueba manual (walking skeleton)

Comprueba con un `claude` real que los hooks llegan a Emacs y que tu
configuración global queda intacta:

1. Anota el hash de tu configuración:

   ```sh
   sha256sum ~/.claude/settings.json
   ```

2. En Emacs: `M-x claude-manager`, `c`, elige un directorio. Se abre la sesión.
3. Escribe `hola` y envíalo. En el panel, la fila pasa a `TRABAJANDO` y al
   terminar el turno a `TERMINÓ` (o a `ESPERA` si estás viendo su buffer).
   Claude no debe notar ninguna espera por Emacs.
4. Repite `sha256sum ~/.claude/settings.json`: el hash debe ser idéntico al del
   paso 1.
