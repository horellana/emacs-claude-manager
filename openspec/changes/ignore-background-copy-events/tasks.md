# Tasks

## 1. Descartar los eventos de las bifurcaciones

- [x] 1.1 En `bin/claude-manager-hook`, salir con 0 y sin escribir nada si `$CLAUDE_JOB_DIR/state.json` tiene un `forkParentSessionId` (decisión 1). Verificar con tests del script, en local y con la forma remota: con la clave no llega nada; sin la variable, vacía, sin archivo, con JSON ilegible o que no es un objeto, o sin la clave (también `null` o vacía), el evento llega; y con una ruta con espacios funciona igual.
- [x] 1.2 Quitar `CLAUDE_JOB_DIR` del entorno del proceso de la terminal en `claude-manager-host-eat.el` (decisión 2), sin cambiar el entorno de Emacs. Verificar con un test que la define en Emacs y comprueba que el proceso lanzado no la recibe y conserva las demás.
- [x] 1.3 Verificar con un test que un evento con otro `session_id` sigue cambiando la conversación guardada, si no existe ya. Cubierto por tests anteriores de `claude-manager-events-test.el`.

## 2. Documentación y verificación

- [x] 2.1 Explicar en `README.md` que las bifurcaciones de `/fork` no cambian la fila, y qué hacer con las sesiones abiertas antes de actualizar.
- [x] 2.2 Ejecutar `nice -n 20 make compile`, `lint` y `test` dentro de `guix shell --pure -m manifest.scm` y verificar que pasan sin avisos.
- [x] 2.3 Prueba manual con sesiones desechables, una local y otra en `mac`: `/fork` con mensaje no cambia estado, título ni conversación, y al retomar se abre la original; tras `←` y `esc` la fila sigue los mensajes y `/clear`; `/background` con mensaje se retoma en la copia; `/branch` sigue actualizando la conversación. Anotar la versión de Claude Code y el resultado.
  - Primer diseño (2026-12-23, descartar todo evento con `CLAUDE_JOB_DIR`): `/fork`, `/clear`, `/branch` y `/background` pasaron en local y en `mac`, pero la revisión encontró que la fila se congelaba tras `←`. Se cambió la decisión 1 y se repite la prueba.
  - Resultado con la regla nueva (2026-12-23, Claude Code 2.1.355 en local y 2.1.357 en `mac`, Emacs aislado con la `CLAUDE_JOB_DIR` de una bifurcación simulada): **pasa** en las dos sesiones. `/fork` no envía nada y `R` retoma la original. Tras `←` y volver, los mensajes, `/clear` y `/branch` siguen actualizando la fila. `/background` con mensaje se retoma en la copia. Después de esta prueba se añadió el tope de 2 s y la comparación de la salida de `jq`, comprobados con los tests automáticos.
