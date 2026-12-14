# Proposal

## Why

Hoy las sesiones de Claude Code viven en ventanas y sesiones de tmux nombradas a mano. Con varias sesiones abiertas no hay forma de saber de un vistazo cuál está trabajando, cuál está bloqueada esperando un permiso y cuál terminó y espera la siguiente instrucción: hay que entrar a mirar una por una. Falta **estado observable** de cada sesión, no un mejor organizador de ventanas.

## What Changes

- Nuevo panel en Emacs (`M-x claude-manager`) que lista en forma plana todas las sesiones de Claude Code lanzadas desde Emacs, ordenadas por atención: bloqueada por permiso > terminó su turno > trabajando > en espera > muerta.
- Cada sesión muestra nombre, tags, estado y tiempo desde el último cambio de estado.
- El nombre lo pone Claude automáticamente (título generado) y el usuario lo puede cambiar; el nombre manual siempre gana.
- Los tags se generan de la raíz del proyecto donde se lanzó la sesión (más la subcarpeta si es distinta) y el usuario los puede editar.
- Keybindings al estilo magit para crear, abrir, renombrar, editar tags, matar, retomar y refrescar, con un menú de ayuda.
- Nombre y tags editados sobreviven a reiniciar Emacs; las sesiones cuyo proceso murió se pueden retomar desde el panel.
- Claude Code corre sin modificar en una terminal dentro de Emacs, con la suscripción del usuario; la configuración global de Claude Code no se modifica.

Fuera de alcance en este cambio:
- Sesiones lanzadas fuera de Emacs (tmux u otra terminal).
- Notificaciones (sonido, escritorio, mensajes) cuando una sesión cambia de estado.
- Agrupación jerárquica o secciones plegables.

## Capabilities

### New Capabilities
- `session-panel`: seguimiento del ciclo de vida y estado de las sesiones de Claude Code lanzadas desde Emacs, su identidad (nombre y tags), su persistencia y el panel que las lista y permite operarlas.

### Modified Capabilities
<!-- Ninguna: el proyecto aún no tiene specs. -->

## Impact

- Código nuevo: paquete Emacs Lisp de este repositorio.
- Dependencias: `claude-code.el` (terminal y canal de hooks vía `emacsclient`), un backend de terminal (`eat` o `vterm`), `transient` para el menú, `project.el` (incluido en Emacs) para la raíz del proyecto, y el servidor de Emacs activo para recibir los hooks.
- CLI `claude`: se usan los flags `--session-id`, `--settings`, `--name` y `--resume`.
- Lectura de un formato interno no documentado de Claude Code (entrada `ai-title` en el transcript) para el nombre automático; tratado como mejor esfuerzo.
- Un archivo de estado local nuevo en el directorio de estado del usuario.
