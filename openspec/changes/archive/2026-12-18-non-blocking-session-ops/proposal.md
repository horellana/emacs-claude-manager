# Proposal

## Why

Crear, retomar y terminar sesiones congela Emacs mientras espera a ssh o a `claude`: hasta ~60-70 s al retomar una sesión remota (preflight, espera del periodo de gracia, verificación del llavero, parada en segundo plano y del huérfano) y ~20 s al retomar una local (`claude agents`, `claude stop` y su espera). Mientras tanto el usuario no puede editar, y `C-g` es la única salida. El paquete ya exige no bloquear al recibir eventos; las acciones del usuario siguen bloqueando.

## What Changes

- Crear, retomar y terminar sesiones pasan a ser **operaciones asíncronas**: el comando vuelve al instante y el trabajo (ssh, `claude agents`, `claude stop`, esperas) continúa con procesos y timers.
- La fila muestra la operación en curso (INICIANDO, RETOMANDO, DETENIENDO) sin cambiar el estado de la sesión. Al crear aparece una fila provisional que no se guarda en el registro hasta lanzar Claude Code.
- Cuando la operación necesita una decisión del usuario a mitad de camino (detener una sesión en segundo plano, terminar un proceso huérfano, la contraseña del llavero), **se pausa** en CONFIRMAR: la fila sube con NECESITA-PERMISO y el usuario responde con `R` sobre la fila, que abre la pregunta en el minibuffer, o cancela con `k`. Ninguna pregunta aparece sola desde un callback. La pausa caduca.
- Una sola operación por sesión: una segunda petición sobre la misma sesión se rechaza con un mensaje. `k` sobre una fila con una operación en curso la cancela y mata sus procesos.
- Los errores que hoy son `user-error` a mitad de la operación (host que no responde, llavero, "no se pudo detener…") se informan con el **mismo texto** en el área de eco y en la fila. Los errores de validación previos (sesión desconocida, no está muerta, directorio inexistente) siguen siendo `user-error` inmediatos.
- **BREAKING (API Lisp)**: `claude-manager-create`, `claude-manager-resume` y `claude-manager-kill` vuelven al instante y aceptan un CALLBACK opcional que recibe el resultado. Ya no devuelven la sesión lista ni señalan los errores tardíos.
- Se eliminan las llamadas síncronas internas: `claude-manager-remote--run`, `claude-manager-core--run-claude` y los bucles con `sleep-for`.
- Depende de `speed-up-ci-tests` (planificador inyectable de timers y tiempos en `defvar`), que se fusiona antes.

## Capabilities

### New Capabilities

Ninguna.

### Modified Capabilities

- `session-panel`: "Emacs no se bloquea" se amplía a las acciones del usuario. Se añaden la operación visible en la fila, la confirmación pausada, una operación por sesión con cancelación y el informe de errores tardíos. "Orden por atención" ordena las filas en CONFIRMAR con NECESITA-PERMISO.
- `remote-sessions`: "Emacs no se bloquea con sesiones remotas" pasa a cubrir también crear, retomar, terminar y el desbloqueo del llavero.

## Impact

- Código: `claude-manager-core.el` (crear, retomar, matar, llavero, paradas), `claude-manager-remote.el` (preflight y verificación de contraseña asíncronos, se elimina `--run`), `claude-manager-commands.el` (`R` y `k` sobre filas con operación), `claude-manager-panel.el` (indicador de operación y orden), `claude-manager-model.el` (operación transitoria por sesión).
- Tests: las ~182 llamadas a `claude-manager-create` y `claude-manager-resume` en 5 archivos de test pasan a esperar el CALLBACK con la cola de timers falsa. Los tests de deadline de `--stop-local-background` y `--await-remote-end` se reescriben.
- Docs: README (comportamiento de `R`, `k` y estados transitorios).
- Sin dependencias nuevas. Sin cambios en el formato del registro.
