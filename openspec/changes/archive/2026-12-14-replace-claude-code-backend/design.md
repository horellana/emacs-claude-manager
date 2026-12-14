# Design

## Context

El motivo está en proposal.md. El estado actual que condiciona el enfoque:

- `core` habla con la terminal solo a través del contrato `claude-manager-host-*` (`start`, `buffer`, `live-p`, `kill`, `on-exit`, `exit-status`). Su única implementación real es `claude-manager-host-claude-code.el`, que llama a `claude-code--start` con `cl-letf` sobre `claude-code--directory` y `claude-code--prompt-for-instance-name`, y termina con `claude-code--kill-buffer`. Las sesiones remotas usan el mismo backend con `ssh` como programa.
- `test/claude-manager-host-contract.el` define el contrato como tests de integración que cada backend instancia con `claude-manager-host-contract-define`. El backend falso de tests ya lo pasa.
- Lo que `claude-code--start` hace con eat hoy: `eat-make`, `eat-term-name` = `xterm-256color`, historial sin límite, desactiva el seguimiento de directorio y las anotaciones de prompt de eat, una función propia de desplazamiento (`recenter -1`), una campana que notifica, `S-RET` y `C-g` en un keymap local, caras remapeadas y `buffer-face-set` con `claude-code-repl-face`, un `sleep-for 0.1` y mostrar el buffer.
- El ajuste de tamaño de claude-code.el es un `advice` global sobre `eat--adjust-process-window-size`. Se aplica a todo buffer cuyo nombre case con `^\*claude:`, sin distinguir mayúsculas.
- Medido en la exploración (Emacs `-nw`, eat 0.9.4, sin claude-code.el), con un proceso que imprime `stty size`:
  - con el buffer mostrado, dividir y unir la ventana actualiza las filas del proceso, en local y a través de `ssh -tt mac`;
  - una sesión que arranca sin mostrarse y se muestra después ve el tamaño de la ventana;
  - creada y mostrada en el mismo comando, el proceso siguió en 24×80 hasta el siguiente cambio de ventana.

## Goals / Non-Goals

**Goals:**
- Un backend sobre la API pública de eat que pase el test de contrato sin cambiar el contrato.
- Que claude-code.el instalado, con o sin sesiones propias abiertas, no afecte a las sesiones de claude-manager.

**Non-Goals:**
- Soportar vterm u otra terminal: el contrato lo permitiría, pero no hay una segunda terminal que lo pida.
- Reproducir los comandos de claude-code.el (enviar región o archivo, su menú transient) o su notificación por campana: el panel ya avisa con PERMISO y TERMINÓ.
- Mantener el backend de claude-code.el como alternativa configurable.

## Decisions

### D1. Crear la terminal con `eat-mode` + `eat-exec` sobre un buffer propio
El backend crea el buffer con un nombre único (D4), activa `eat-mode`, fija las variables locales (D3) y llama a `eat-exec` con el programa y los argumentos. `eat-exec-hook` sigue sirviendo para capturar el proceso en cuanto existe, como hoy.
- **Alternativa: `eat-make`.** Nombra el buffer `*NAME*` y reutiliza un buffer que ya tenga proceso. Las variables locales que leen `eat-exec` (como `TERM`) habría que fijarlas antes de que exista el buffer. Se descarta por eso.

### D2. Tamaño: el ajuste propio de eat, más una sincronización explícita al mostrar
Se usa la función de ajuste que eat registra en el proceso (`adjust-window-size-function`). La sesión sigue arrancando sin mostrarse. Además, cuando el buffer de una sesión pasa a mostrarse en una ventana (`window-buffer-change-functions` local), el backend iguala el tamaño del proceso al de la terminal con `set-process-window-size`. Eso cubre el caso medido de crear y mostrar en el mismo comando.
- **Mecanismo elegido (implementación).** El envoltorio con el que `eat-exec` lanza el programa (`sh -c "stty rows 24 columns 80 sane; exec …"`) pisa un tamaño fijado justo al crear y mostrar (T23: el proceso se quedaba en 24×80). No hay un evento para el fin del envoltorio, y esperar a la primera salida del programa no sirve con programas que callan al arrancar. Por eso, además del gancho al mostrar, el backend vuelve a igualar el tamaño con dos timers (0,3 s y 2 s tras el arranque), que no bloquean Emacs. Cada sincronización comprueba que el proceso siga vivo (T27) y usa `eat-term-size`.
- **Alternativa: quitar el `advice` de claude-code.el al cargar.** Cambiaría el comportamiento de las sesiones del usuario en claude-code.el. Se descarta.
- **Alternativa: confiar solo en el ajuste de eat.** Deja el caso de crear y mostrar en el mismo comando en 24×80 hasta el primer cambio de ventana.

### D3. Configuración local del buffer
- `eat-term-name` = `xterm-256color`. En las sesiones remotas no cambia nada: el script remoto ya fija `TERM` y `COLORTERM`.
- Historial sin límite (`eat-term-scrollback-size` nil).
- Desactivados el seguimiento de directorio, el historial de comandos y las anotaciones de prompt de eat.
- `process-adaptive-read-buffering` nil al crear el proceso, para evitar parpadeo.
- Keymap local con padre el de eat: `S-RET` envía `ESC RET` (salto de línea en el input de Claude Code) y `C-g` envía Esc.
- Sin función de desplazamiento propia ni `sleep-for`: con el tamaño correcto basta el desplazamiento de eat, y un `sleep-for` bloquearía Emacs. Si al probar contra `mac` el input no queda fijo abajo, se añade la función de desplazamiento en una tarea aparte, con su medición.
- Sin cara de fuente propia en esta versión.

### D4. Nombre del buffer
`*claude-manager:<lugar>*`, con `<lugar>` = `<host>:<nombre del directorio>` para sesiones remotas y `<nombre del directorio>` para locales. Un buffer con el mismo nombre se distingue con `generate-new-buffer-name` (`<2>`). El nombre no empieza por `*claude:`, así que el `advice` de claude-code.el no lo toca (requisito de independencia).
- **Alternativa: `*claude:…*`.** Era más corto, pero caía bajo el `advice` de claude-code.el.
- `<host>` es el host sin usuario ni puerto (`/ssh:hector@mac#2222:/x/proj` → `mac`), la misma clave que usa la caché de contraseñas.
- El backend recibe el `<lugar>` en un slot del constructor (`:label`). `core` ya construye un backend por cada lanzamiento remoto y le pasa `:label "<host>:<dir>"`. Para las sesiones locales, el backend usa el nombre de `dir`. El contrato `host-*` no cambia. Por eso `core` sí cambia, aunque la propuesta decía que no: construye el backend con la etiqueta, y su respaldo, cuando `claude-manager-default-backend-function` es nil, pasa a ser el backend de eat.
  - **Alternativas descartadas:** un argumento nuevo en `claude-manager-host-start` (cambiaría el contrato) y una variable dinámica alrededor de `host-start` (acoplamiento oculto).
- El buffer de una sesión que termina sola se conserva (comportamiento por defecto de eat). Al retomar esa sesión, el buffer nuevo recibe un sufijo `<2>`.

### D5. Terminar
`kill` llama a `eat-kill-process` y mata el buffer, igual que el backend actual pero sin `claude-code--kill-buffer`. La espera de 12 s de las sesiones remotas en `core` no cambia.

### D6. Dependencias y elección del backend
- `claude-manager.el` requiere el backend nuevo, que fija `claude-manager-default-backend-function`.
- Se borra `claude-manager-host-claude-code.el`.
- `manifest.scm` quita `emacs-claude-code-pinned` y deja `emacs-eat`.
- La cabecera `Package-Requires` cambia `claude-code` por `eat`.

### D7. Prueba con claude-code.el instalado
El test del escenario «claude-code.el instalado y en uso» se ejecuta una vez, antes de quitar claude-code.el del manifest (3.2). El resultado queda registrado aquí. Después, el test se salta, porque claude-code.el ya no está disponible.

Resultado (2026-12-14, antes de quitar claude-code.el del manifest): el test `claude-manager-host-eat-nw-height-changes-are-followed-with-the-old-package-loaded-and-in-use` pasa con claude-code.el cargado, `claude-code-optimize-window-resize` activa y una sesión de claude-code.el abierta. Filas×columnas medidas, iguales para el proceso, eat y la ventana: completo 37×118, dividido 18×118, unido 37×118.

## Risks / Trade-offs

- [Se pierden en estos buffers los comandos y la cara de claude-code.el.] → Documentado en el README como cambio incompatible. El usuario confirmó que solo usa `S-RET` y `C-g`, que se replican.
- [eat no expone su ajuste de tamaño como API pública; si cambia, D2 podría romperse.] → El test de contrato y un test de integración miden filas con `stty size` dentro de la terminal.
- [Sin la función de desplazamiento de claude-code.el, eat podría desplazar la ventana distinto al redibujar.] → Se comprueba contra `mac` en la prueba manual. La función se añade solo si hace falta (D3).
- [Las sesiones vivas al actualizar siguen con el código cargado antes.] → Solo hasta reiniciar Emacs. El registro no guarda nada del backend.

## Prueba contra el host real (tarea 4.1)

Ejecutada el 2026-12-14 con `claude` 2.1.346 real, en Emacs `-nw` bajo `script` (terminal de 50×160). Un script de prueba ejecutó los pasos con los comandos del paquete (`claude-manager-create`, `-kill`, `-resume`) y con las teclas enviadas por `execute-kbd-macro`. Usó un registro y un servidor de Emacs propios. Sesión local en `~/Projects/cv-maker` y remota en `/ssh:mac:/Users/hector/work/synapse`. El tamaño del proceso se midió con `stty -F` sobre su tty en local y con `stty -f` sobre la tty del `claude` remoto en `mac`.

| Paso | Local: proceso / eat / ventana | `mac`: proceso / eat / ventana |
|------|--------------------------------|--------------------------------|
| Crear sin mostrar, luego mostrar | 47×158 en los tres | 47×158 en los tres |
| Dividir la ventana (solo alto) | 23×158 en los tres | 23×158 en los tres |
| Unir | 47×158 en los tres | 47×158 en los tres |
| Dividir a lo ancho | 47×77 en los tres | 47×77 en los tres |
| Unir | 47×158 en los tres | 47×158 en los tres |
| Retomar (`R`) tras `k` | 47×158 en los tres | 47×158 en los tres |

- Nombre del buffer: `*claude-manager:cv-maker*` y `*claude-manager:mac:synapse*`. Tras matar y retomar, el mismo nombre, sin sufijo. El buffer anterior ya no existe tras `k`.
- `S-RET`: el input queda en dos líneas (`hola` / `mundo`), sin enviarse, y la sesión sigue en `idle`.
- `RET`: la sesión pasa a TRABAJANDO, Claude responde y vuelve a `idle`.
- `C-g` durante un turno largo: Claude muestra «Interrupted» y la sesión vuelve a `idle`.
- La línea de estado y el modo quedan siempre en las últimas filas de la ventana, bajo el input, en todos los pasos y tamaños.
- El input no salta: durante los turnos se muestreó cada 0,2 s el inicio de la ventana y la fila del cursor. Fueron constantes (inicio 1, fila 44) en local y en `mac`. No hace falta la función de desplazamiento de D3.

## Migration Plan

- Actualizar el paquete: en el `manifest.scm` del repo y en el paquete Guix del usuario se quita `emacs-claude-code-pinned`.
- Reiniciar Emacs. Las sesiones MUERTAS se retoman con el backend nuevo.
- Vuelta atrás: revertir el PR. El registro es compatible en los dos sentidos.
