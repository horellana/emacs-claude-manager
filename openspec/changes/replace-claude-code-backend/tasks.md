# Tasks

## 1. Backend sobre eat

- [x] 1.1 Crear `claude-manager-host-eat.el` con `start`, `buffer`, `live-p`, `kill`, `on-exit` y `exit-status` sobre un buffer propio con `eat-mode` + `eat-exec` (D1, D5), con el código de salida guardado en el sentinel antes de las funciones de salida. Verificación: `claude-manager-host-contract-define` instanciado para el backend nuevo pasa completo.
- [x] 1.2 Configuración local del buffer (D3): `eat-term-name` `xterm-256color`, historial sin límite y desactivados el seguimiento de directorio, el historial de comandos y las anotaciones de prompt. Verificación: un test comprueba `TERM=xterm-256color` en el entorno del proceso; otro escribe más líneas que el alto de la terminal y comprueba que la primera sigue en el buffer (requisito «Historial completo de la terminal»).
- [x] 1.3 Teclas (D3): `S-RET` envía `ESC RET` y `C-g` envía Esc, con el keymap de eat como padre. Verificación: tests con un proceso que registra los bytes recibidos comprueban `\e\r` para `S-RET`, `\e` para `C-g` y `\r` para `RET` (escenarios de «Teclas propias del buffer de una sesión»).
- [x] 1.4 Nombre del buffer (D4): `*claude-manager:<host>:<dir>*` o `*claude-manager:<dir>*`, único con `generate-new-buffer-name`, y que no case con `^\*claude:` sin distinguir mayúsculas. Verificación: tests de los escenarios de «Nombre del buffer de una sesión» (local, remota, dos en el mismo directorio sin preguntar) y uno que comprueba el nombre contra ese patrón.

## 2. Tamaño de la terminal

- [x] 2.1 Sincronizar el tamaño al mostrar (D2): cuando el buffer pasa a mostrarse en una ventana, igualar el tamaño del proceso al de la terminal. Verificación: test de integración en Emacs interactivo (`-nw` bajo `script`) con un proceso que imprime `stty size`. Comprueba que, tras crear sin mostrar y luego mostrar, y también tras crear y mostrar en el mismo comando, el proceso ve el tamaño de eat.
- [x] 2.2 Cambios solo de alto. Verificación: en el mismo entorno, dividir y unir la ventana actualiza las filas del proceso; repetido con claude-code.el cargado, `claude-code-optimize-window-resize` activa y una sesión de claude-code.el abierta, el resultado no cambia (escenario «claude-code.el instalado y en uso»).

## 3. Cambiar de backend y quitar claude-code.el

- [x] 3.1 Hacer del backend nuevo el predeterminado en `claude-manager.el` y borrar `claude-manager-host-claude-code.el` y su test. Los tests de pipeline, `boundary` y de sesiones remotas que usaban el backend real pasan a usar el nuevo. Verificación: `make test` pasa completo; `grep -r 'claude-code[-.]' *.el test/` solo encuentra el test de independencia de 2.2; `make compile` y `make lint` limpios.
- [x] 3.2 Dependencias (D6): `Package-Requires` sin `claude-code`, `manifest.scm` sin `emacs-claude-code-pinned`. Verificación: en `guix shell --pure -m manifest.scm`, `make test` y `make compile` pasan sin claude-code.el disponible (escenario «Emacs sin claude-code.el»), salvo el test de 2.2, que se salta si claude-code.el no está.
- [x] 3.3 README: requisitos e instalación sin claude-code.el, el cambio incompatible (comandos y cara de claude-code.el, nombre de los buffers), `S-RET` y `C-g`, y la nota para quien empaqueta (quitar `emacs-claude-code-pinned`). Verificación: el README no menciona claude-code.el salvo en la nota de migración.

## 4. Prueba contra el host real

- [x] 4.1 Con `claude` real en local y en `mac`: crear, mostrar, dividir y unir la ventana, `S-RET`, `RET`, `C-g`, `k` y `R`. Verificación: en cada paso, `stty -f` sobre la tty del `claude` remoto da las mismas filas y columnas que `eat-term-size`; la línea de estado queda visible bajo el input y el input no salta al redibujar. El resultado queda registrado en design.md. Si el input salta, se añade la función de desplazamiento de D3 con su propio test.
