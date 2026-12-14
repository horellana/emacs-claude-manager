# Proposal

## Why

Las sesiones corren en una terminal eat que se crea a través de claude-code.el. claude-code.el trae activa `claude-code-optimize-window-resize`: cuando cambia solo el alto de la ventana, eat redimensiona su terminal pero el proceso no se entera. En una sesión remota en `mac` se midió que eat dibuja 57 filas mientras `claude` cree tener 60. Por eso la línea de estado bajo el input no se ve y el input salta en cada redibujado.

Además, el backend depende de funciones internas de claude-code.el (`claude-code--start`, `claude-code--kill-buffer`, `claude-code--prompt-for-instance-name`) y de un commit fijado de ese paquete. En la exploración, eat sin claude-code.el mantuvo sincronizados el tamaño de la terminal y el del proceso, en local y a través de `ssh -tt`.

## What Changes

- Nuevo backend de terminal propio sobre la API pública de eat (`eat-make`, `eat-kill-process`, `eat-term-size`), que implementa el contrato `claude-manager-host-*` actual y pasa su test de contrato.
- El backend nuevo pasa a ser el predeterminado. Se elimina `claude-manager-host-claude-code.el` y sus tests. **BREAKING**: claude-manager deja de depender de claude-code.el. Sus comandos (enviar región, su menú, sus atajos) y su cara `claude-code-repl-face` ya no aplican en los buffers de las sesiones.
- La terminal de cada sesión tiene siempre el tamaño de la ventana que la muestra, también al cambiar solo el alto, en sesiones locales y remotas.
- En el buffer de una sesión, `S-RET` inserta un salto de línea en el input de Claude y `C-g` le envía Esc.
- El buffer de una sesión se nombra `*claude-manager:<host>:<directorio>*` (sin host si es local), en vez de `*claude:~/:<id>*`. El prefijo deja de ser `*claude:` porque claude-code.el trata como suyo cualquier buffer con ese prefijo.
- Historial de la terminal sin límite y `TERM=xterm-256color` en las sesiones locales, como hasta ahora.
- Se quita la dependencia fijada de claude-code.el de `manifest.scm` y de la documentación.

## Capabilities

### New Capabilities
- `session-terminal`: la terminal donde corre cada sesión dentro de Emacs: su tamaño respecto a la ventana, las teclas propias y el nombre de su buffer.

### Modified Capabilities

## Impact

- Código: nuevo `claude-manager-host-eat.el`; se elimina `claude-manager-host-claude-code.el`. `claude-manager.el` y la elección del backend predeterminado cambian. `core` cambia en cómo construye el backend: le pasa la etiqueta del buffer y su respaldo es el backend de eat (D4). `remote`, `panel` y el registro no cambian, y el contrato `host-*` se mantiene.
- Tests: el backend nuevo pasa `claude-manager-host-contract-define`; se eliminan los tests del backend de claude-code.el; los tests de pipeline y de sesiones remotas que usan el backend real pasan a usar el nuevo.
- Dependencias: `manifest.scm` deja de incluir `emacs-claude-code-pinned`; `eat` pasa a ser dependencia directa. El paquete Guix del usuario debe quitar `emacs-claude-code-pinned`.
- Registro: sin cambios de formato. Las sesiones muertas se retoman con el backend nuevo; las vivas al actualizar siguen con el código anterior hasta reiniciar Emacs.
- Documentación: README (requisitos, instalación, limitaciones conocidas).
