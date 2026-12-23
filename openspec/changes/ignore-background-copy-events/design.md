# Design

## Context

El hook recibe el identificador de la fila (`emacs_id`) como argumento y manda cada evento al canal. `claude-manager-events-receive` guarda el `session_id` del evento como `claude-session-id` de la fila si es distinto. Así se sigue a `/clear`, que cambia de conversación dentro del mismo proceso, pero también se acepta el id de cualquier copia que herede el hook.

Se midió con un hook de prueba en una sesión local (Claude Code 2.1.355, 2026-12-23), anotando evento, id y nombres de variables de entorno:

| Origen del evento | `session_id` | `CLAUDE_JOB_DIR` |
|---|---|---|
| Sesión en primer plano | el de la sesión | no está |
| La misma, tras `/clear` | nuevo | no está |
| Copia de `/fork` | nuevo | definida |
| Copia de `/background` | nuevo | definida |
| La misma terminal tras `←` y `esc` | nuevo | definida |

La última fila la encontró la revisión del primer diseño, que descartaba todo evento con `CLAUDE_JOB_DIR`: la fila se habría quedado congelada mientras el usuario seguía trabajando en ella. Se midió entonces el `state.json` de esa carpeta, en local (2.1.355) y en `mac` (2.1.357): el de una bifurcación tiene la clave `forkParentSessionId` ya en su primer evento; el de `/background`, el de `←` y el de esta tras `/clear` no la tienen.

Las copias heredan además el entorno de la sesión original. La documentación de Claude Code dice que `CLAUDE_JOB_DIR` se define en cada sesión en segundo plano y la heredan las órdenes de shell que ejecuta. No menciona los hooks de forma explícita.

## Goals / Non-Goals

**Goals:**
- Que una bifurcación no cambie la fila de la que salió.
- Que la fila siga siempre a la conversación de su terminal, también tras `←`.
- No perder el seguimiento de `/clear`, `/resume`, `/branch` y `/background`.

**Non-Goals:**
- Mostrar en el panel las copias en segundo plano como filas propias.
- Corregir el id de filas que ya lo tengan cambiado por una copia.
- Descartar los eventos de un agente nuevo lanzado desde la vista de agentes en la terminal de la fila. También heredan el hook (visto en la prueba manual). Su `state.json` se distingue por `template`, pero si ese valor cambiara la fila se congelaría tras `←`; se deja para otro cambio.

## Decisions

1. **Descartar en el hook las bifurcaciones, por `forkParentSessionId`.** Si `CLAUDE_JOB_DIR` está definida y no vacía, y el objeto de `$CLAUDE_JOB_DIR/state.json` tiene un `forkParentSessionId` que es un texto no vacío, el script sale con 0 sin abrir el canal. Lo lee con el `jq` y el `timeout` que ya recibe como argumentos, con un tope de 2 s, y compara la salida en lugar del código de salida, porque `jq -e` 1.6 da 0 con un archivo vacío. En cualquier otro caso (sin carpeta, sin archivo, JSON ilegible, sin la clave) envía el evento: es preferible una fila que siga a una copia, como hasta ahora, que una fila congelada. Está cerca del origen, vale igual en local y en remoto, y no cambia el formato de los mensajes. Alternativas descartadas:
   - Descartar todo evento con `CLAUDE_JOB_DIR`: congela la fila tras `←`.
   - Buscar en los transcripts la entrada `continued-in` que lleva a la copia: hay que recorrer todos los de la carpeta en cada evento de una bifurcación.
   - Registrar `SessionStart` y descartar `source: "fork"`: también lo emiten `/branch`, `/background` y `←`.
   - Aceptar un id nuevo solo tras un `SessionEnd` con motivo `clear` o `resume`: los eventos pueden llegar desordenados, porque cada uno viaja en su propio `nc`.
   - Comparar la cadena de procesos con el pid de la terminal: el `claude` de una bifurcación puede ser descendiente del original, y en remoto Emacs no conoce el pid.

2. **Lanzar sin `CLAUDE_JOB_DIR`.** La terminal quita la variable del entorno del proceso que arranca. Sin esto, un Emacs iniciado desde una bifurcación la pasaría a todas sus sesiones y ninguna enviaría eventos. En remoto no hace falta: `sshd` da un entorno nuevo.

## Risks / Trade-offs

- [`state.json` y `forkParentSessionId` son internos de Claude Code y pueden cambiar] → Mejor esfuerzo: si faltan, los eventos de la bifurcación vuelven a llegar, que es el comportamiento anterior. La prueba manual lo comprueba con la versión instalada.
- [Una lectura de `state.json` por cada evento de una sesión en segundo plano] → Es un archivo pequeño y un `jq` más; las sesiones en primer plano no la hacen.
- [Si el usuario abre una bifurcación dentro de la terminal de la fila, desde la vista de agentes, sus eventos no llegan] → La fila representa la conversación original. Se documenta.
