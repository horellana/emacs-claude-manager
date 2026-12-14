# claude-manager

Panel al estilo magit que lista las sesiones de Claude Code lanzadas desde
Emacs, ordenadas por cuánto necesitan tu atención. Con varias sesiones abiertas
ves de un vistazo cuál espera un permiso, cuál terminó y cuál sigue trabajando.

Claude Code corre sin modificar en una terminal dentro de Emacs (vía
`claude-code.el`), con tu propia cuenta.

## Estados

El panel ordena las filas de más a menos urgente:

| Estado       | Significado                                                              |
|--------------|--------------------------------------------------------------------------|
| `PERMISO`    | Claude está bloqueado esperando que apruebes o rechaces un permiso.      |
| `TERMINÓ`    | Claude terminó su turno y no has visto la sesión todavía.                |
| `TRABAJANDO` | Claude está procesando un prompt o ejecutando herramientas.              |
| `ESPERA`     | Sesión viva, sin nada pendiente (por ejemplo, ya viste que terminó).     |
| `MUERTA`     | El proceso de `claude` ya no existe. Se puede retomar.                   |

Cada fila muestra estado, nombre, tags y el tiempo desde el último cambio de
estado (`10s`, `5m`, `2h`, `3d`). Pasar a ver el buffer de una sesión en
`TERMINÓ` la deja en `ESPERA`.

## Requisitos

- Emacs 30.1 o superior.
- [claude-code.el](https://github.com/stevemolitor/claude-code.el) en el commit
  `03199df` (rama principal de stevemolitor). El paquete `emacs-claude-code`
  0.10.1 de Guix empaqueta otro código, sin la API que usa este proyecto
  (`claude-code-program-switches`, `claude-code-event-hook`): no sirve.
- `eat` (terminal) y `transient` (menú `?`).
- `jq`, que usa el script de hooks.
- La CLI `claude`, con sesión iniciada con tu propia cuenta. Funciona con la
  suscripción; no hace falta una clave de API.
- El servidor de Emacs: lo reciben los hooks por `emacsclient`. Si no está
  activo, se arranca solo al crear la primera sesión y se avisa con un mensaje.

## Instalación

### Con Guix

Para desarrollo o para probarlo sin instalar nada, el `manifest.scm` del
repositorio reúne Emacs, el commit fijado de `claude-code.el`, `eat`,
`transient` y `jq`:

```sh
guix shell -m manifest.scm
```

Dentro de ese entorno, carga el paquete desde el repositorio:

```sh
emacs -Q -L . --eval "(require 'claude-manager)"
```

### Con `package-vc-install`

Instala primero `claude-code.el` en el commit indicado (`eat` y `transient`
vienen de ELPA/NonGNU ELPA), y luego este paquete:

```elisp
(package-vc-install '(claude-code :url "https://github.com/stevemolitor/claude-code.el"
                                  :rev "03199df8b3a1e9cd4857f0851f7a912ba524aff3"))
(package-vc-install "URL-DE-ESTE-REPOSITORIO")
```

Después:

```elisp
(require 'claude-manager)
```

## Uso

`M-x claude-manager` abre el panel (`*claude-manager*`).

| Tecla | Acción                                                                  |
|-------|-------------------------------------------------------------------------|
| `RET` | Abrir el buffer de la sesión de la fila                                 |
| `c`   | Crear una sesión en un directorio que eliges                            |
| `r`   | Renombrar (texto vacío borra el nombre manual)                          |
| `t`   | Editar los tags                                                         |
| `k`   | Terminar el proceso (pide confirmación)                                 |
| `x`   | Olvidar una sesión muerta (pide confirmación)                           |
| `R`   | Retomar una sesión muerta                                               |
| `g`   | Refrescar                                                               |
| `n` / `p` | Fila siguiente / anterior                                           |
| `?`   | Menú con todos los comandos                                             |

### Nombres

El nombre que se muestra sale, por prioridad, de:

1. El que pones a mano con `r`. Nunca se sobrescribe.
2. El título que genera Claude, que se lee al terminar un turno.
3. El nombre de la carpeta de la sesión.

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

Si el archivo está corrupto o es de una versión desconocida, el panel arranca
vacío, avisa y mueve el archivo a `sessions.eld.bad-<fecha>` sin modificarlo.

## Cómo funciona

Al lanzar cada sesión se pasa a `claude` un `--settings` con hooks propios de
esa sesión. Cada hook ejecuta `bin/claude-manager-hook`, que recorta el
payload con `jq` y lo envía a este Emacs con `emacsclient --no-wait`, sin
esperar respuesta. El estado se deduce de esos eventos y de la muerte del
proceso, no de interpretar el texto de la terminal.

Tu `~/.claude/settings.json` no se modifica nunca. Como los hooks viajan solo
en las sesiones lanzadas por el paquete, las sesiones de otras terminales ni
siquiera llaman a Emacs, y tampoco aparecen en el panel.

## Limitaciones

- Solo se muestran sesiones lanzadas desde Emacs con este paquete (no tmux ni
  otras terminales).
- El título automático lee un formato interno y no documentado del transcript
  de Claude Code (entrada `ai-title`). Es mejor esfuerzo: si falla, se usa el
  nombre de la carpeta.
- El backend de `claude-code.el` usa funciones internas de ese paquete
  (`claude-code--start` y otras), así que una actualización de `claude-code.el`
  puede romperlo. Por eso se fija el commit `03199df`.
- Un evento que espera más de 60 s a que un Emacs ocupado lo atienda se pierde.
  El siguiente evento corrige el estado.
- No hay notificaciones (sonido, escritorio) cuando una sesión cambia de estado.
- Varios Emacs compartiendo el mismo registro no están soportados: gana el
  último que escribe.

## Desarrollo

```sh
guix shell --pure -m manifest.scm -- make test        # todo salvo benchmarks
guix shell --pure -m manifest.scm -- make test-unit   # sin integración, lentos ni bench
guix shell --pure -m manifest.scm -- make test-bench  # solo mediciones
guix shell --pure -m manifest.scm -- make compile     # byte-compile con warnings como error
```

Los tests nunca ejecutan el `claude` real: usan un backend falso y un `claude`
de mentira, así que no consumen la suscripción.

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
