# Tasks

## 1. Descartar los eventos de las copias

- [ ] 1.1 En `bin/claude-manager-hook`, salir con 0 y sin escribir nada si `CLAUDE_JOB_DIR` está definida y no vacía (decisión 1). Verificar con tests del script, en local y con la forma remota: con la variable no llega nada al canal; vacía o sin definir, el evento llega como hasta ahora.
- [ ] 1.2 Quitar `CLAUDE_JOB_DIR` del entorno del proceso de la terminal en `claude-manager-host-eat.el` (decisión 2), sin cambiar el entorno de Emacs. Verificar con un test que la define en Emacs y comprueba que el proceso lanzado no la recibe y conserva las demás.
- [ ] 1.3 Verificar con un test que un evento en primer plano con otro `session_id` sigue cambiando la conversación guardada, si no existe ya.

## 2. Documentación y verificación

- [ ] 2.1 Explicar en `README.md` que las copias de `/fork` y `/background` no cambian la fila, y que las sesiones abiertas antes de actualizar siguen con el hook anterior hasta retomarlas.
- [ ] 2.2 Ejecutar `nice -n 20 make compile`, `lint` y `test` dentro de `guix shell --pure -m manifest.scm` y verificar que pasan sin avisos.
- [ ] 2.3 Prueba manual con sesiones desechables, una local y otra en `mac`: `/fork` con mensaje no cambia estado, título ni conversación, y al retomar se abre la original; `/background` con mensaje se retoma en la copia; `/clear` y `/branch` siguen actualizando la conversación. Anotar la versión de Claude Code y el resultado.
