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

Las copias heredan además el entorno de la sesión original. La documentación de Claude Code dice que `CLAUDE_JOB_DIR` se define en cada sesión en segundo plano y la heredan las órdenes de shell que ejecuta. No menciona los hooks de forma explícita.

## Goals / Non-Goals

**Goals:**
- Que la fila siga siempre a la conversación de su terminal.
- No perder el seguimiento de `/clear`, `/resume` y `/branch`.

**Non-Goals:**
- Mostrar en el panel las copias en segundo plano como filas propias.
- Corregir el id de filas que ya lo tengan cambiado por una copia.

## Decisions

1. **Descartar en el hook, por `CLAUDE_JOB_DIR`.** Si la variable está definida y no vacía, el script sale con 0 antes de leer la entrada o abrir el canal. Es el punto más cercano al origen, vale igual en local y en remoto, y no cambia el formato de los mensajes. Alternativas descartadas:
   - Registrar `SessionStart` y descartar `source: "fork"`: también lo emite `/branch`, que sigue en primer plano, y Emacs tendría que recordar qué ids son copias.
   - Aceptar un id nuevo solo tras un `SessionEnd` con motivo `clear` o `resume`: los eventos pueden llegar desordenados, porque cada uno viaja en su propio `nc`.
   - Comparar la cadena de procesos con el pid de la terminal: el `claude` de una copia de `/fork` puede ser descendiente del original, y en remoto Emacs no conoce el pid.

2. **Lanzar sin `CLAUDE_JOB_DIR`.** La terminal quita la variable del entorno del proceso que arranca. Sin esto, un Emacs iniciado desde una sesión en segundo plano la pasaría a todas sus sesiones y ninguna enviaría eventos. En remoto no hace falta: `sshd` da un entorno nuevo.

3. **`/background` se resuelve solo al retomar.** Hoy, con `/background MENSAJE`, el evento de la copia adelanta el id nuevo. Al descartarlo, la fila conserva el antiguo y la continuación se encuentra por `continued-in`, como ya ocurre cuando la copia no emite eventos.

## Risks / Trade-offs

- [`CLAUDE_JOB_DIR` podría dejar de llegar a los hooks] → Se volvería al comportamiento actual, sin perder eventos. La prueba manual lo comprueba con la versión instalada.
- [Claude Code podría definirla también en primer plano] → La fila dejaría de recibir eventos. Es visible enseguida, y la prueba manual comprueba que la sesión en primer plano sigue enviando los suyos.
- [Tras `/background MENSAJE` se depende solo de `continued-in`, un formato interno] → Si faltara, `R` abriría la conversación antigua. Se acepta: ya era así con `/background` sin mensaje.
- [Al abrir una copia con `claude attach`, sus eventos tampoco llegan] → Es lo esperado: esa terminal no es la de la fila.
