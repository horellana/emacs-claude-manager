# Tasks

## 1. Descartar los eventos de los agentes

- [x] 1.1 Ampliar el filtro de `bin/claude-manager-hook` con la regla de las dos señales (decisión 1), en la misma lectura que la de bifurcaciones. Verificar con tests del script, en local y con la forma remota: un agente (`template` `claude` o de otro nombre, sin `interactiveLineage` o con `false`) no envía nada; envían `bg` con y sin `interactiveLineage`, otro `template` con `interactiveLineage` `true`, y `template` ausente, vacío o que no es un texto; las bifurcaciones siguen descartadas.
- [x] 1.2 Verificar con un test sobre el canal que, tras un evento de un agente, la fila conserva su estado y su conversación, y que un evento posterior de la sesión la actualiza.

## 2. Documentación y verificación

- [x] 2.1 En `README.md`, quitar la limitación sobre los agentes lanzados desde la vista, ampliar la del archivo interno y decir que un agente abierto en la terminal de la fila no la actualiza.
- [x] 2.2 Ejecutar `nice -n 20 make compile`, `lint` y `test` dentro de `guix shell --pure -m manifest.scm` y verificar que pasan sin avisos.
- [x] 2.3 Prueba manual con sesiones desechables, una local y otra en `mac`: `←`, lanzar un agente y otro con `@Explore`, y comprobar que la fila no cambia, tampoco su nombre con el agente abierto en la terminal (el título de la terminal no pasa por el hook); volver, enviar un mensaje, `/clear` y `/branch`, y comprobar que la fila los sigue; cerrar y retomar, que abre la sesión; `/background` con mensaje, que se retoma en la copia; `/fork`, que sigue sin cambiar la fila. Anotar también los campos de una copia de `/background`, la versión de Claude Code y el resultado.
  - Resultado (2026-12-23, Claude Code 2.1.355 en local y 2.1.357 en `mac`): pasa en las dos máquinas, salvo el nombre de la fila. Los agentes, con y sin `@Explore`, y uno abierto en la terminal no enviaron ningún evento a la fila; mensaje, `/clear` y `/branch` la actualizaron; retomar abrió la sesión, y tras `/background`, la copia; `/fork` no la cambió.
  - Campos: agentes, `template` `claude` y sin `interactiveLineage`; copia de `/background`, `bg` y `true`, así que sus eventos se envían.
  - El nombre automático sí cambia mientras la vista de agentes o un agente están abiertos en la terminal, porque sale del título de terminal y no de los eventos. Vuelve al regresar a la sesión. Se documenta en `README.md`.
