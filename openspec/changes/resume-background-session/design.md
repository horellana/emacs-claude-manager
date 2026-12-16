# Design

## Context

Hoy, al retomar, solo se comprueba si queda un proceso vivo de la conversación, y solo en remoto: el preflight busca con `pgrep -f "--(resume|session-id) ID"` y devuelve `:orphan` con su grupo de procesos. Después, `claude-manager-core--resume-remote` pregunta y termina ese grupo con un segundo `ssh` limitado a 15 s. En local, `claude-manager-resume` lanza `--resume` sin comprobar nada.

Una sesión en segundo plano de Claude Code no aparece en esa búsqueda, porque su proceso es `claude bg-spare --bg-spare <socket>`, hijo de `claude bg-pty-host` y de `claude daemon run`. Lo que el host sí ofrece, según se observó en `mac` con Claude Code 2.1.346:

- `claude agents --json` (sin `--all`) imprime un array JSON con las sesiones activas. Cada entrada de segundo plano tiene `kind: "background"`, `id` (el id corto, 8 hex), `sessionId` (el UUID completo), `state` y `pid`, que puede ser `null`. Las sesiones detenidas (`state: "stopped"`) solo salen con `--all`. Tarda entre 0,11 y 0,14 s.
- `claude stop <id>` detiene la sesión y conserva la conversación. Después, `claude --resume` funciona.
- Si se lanza `claude --resume <uuid>` mientras la sesión sigue en segundo plano, sale con código 1 y el mensaje "That session is running in the background (<id>)…".

## Goals / Non-Goals

**Goals:**
- No lanzar `--resume` sobre una conversación que sigue en segundo plano, ni en local ni en remoto.
- Ofrecer detenerla, con el mismo patrón de pregunta y espera limitada que ya se usa con el huérfano remoto.
- Ninguna conexión ssh extra cuando la conversación no está en segundo plano.

**Non-Goals:**
- Abrir la sesión en segundo plano con `claude attach` desde Emacs. Esa sesión no lleva los hooks de `--settings`, así que el panel no recibiría sus eventos. El mensaje de rechazo solo dice cómo abrirla a mano.
- Detectar procesos interactivos locales vivos de la conversación (el caso del huérfano en local). Es un hueco aparte.
- Mostrar en el panel las sesiones en segundo plano que no se lanzaron desde Emacs (fuera de alcance según `CLAUDE.md`).

## Decisions

1. **Fuente: `claude agents --json`.** Es la única interfaz que relaciona el `sessionId` con el id corto que necesita `claude stop`. Alternativas descartadas: `pgrep` del `bg-spare`, porque su línea de órdenes no lleva el id de la conversación, y leer los sockets o archivos de `/tmp/cc-daemon-*`, que son un formato interno sin contrato y dependen del sistema operativo.

2. **Qué cuenta como "sigue en segundo plano":** cualquier entrada de la lista sin `--all` con `kind == "background"` y `sessionId` igual al `claude-session-id` de la sesión, sea cual sea su `state` o aunque `pid` sea `null`. Se observaron entradas `blocked` sin `pid` en la lista. No se ha comprobado si `--resume` las rechaza, pero detenerlas conserva la conversación, así que tratarlas como activas es lo seguro. Las entradas `interactive` no cuentan: en remoto ya las cubre el huérfano.

3. **Un solo intérprete del JSON, en Elisp.** Una función pura recibe el texto de `claude agents --json` y el UUID, y devuelve el id corto o nil. Devuelve nil si el JSON es inválido, no es un array o no hay coincidencia. El id devuelto debe cumplir `\`[A-Za-z0-9][A-Za-z0-9_-]\{0,63\}\'`: el primer carácter es alfanumérico para que un id como `--all` no llegue a `claude stop` como opción. Si no cumple, se descarta como no coincidencia y se registra con `message`. Si varias entradas de segundo plano tienen el mismo `sessionId`, se devuelve la primera del array; las demás siguen listadas, así que la espera de la parada falla y no se lanza nada. Así se valida en el borde, en un solo sitio, y se prueba sin procesos.
   - En remoto, el script del preflight añade una línea `agents=<JSON>` con la salida de `timeout 5 claude agents --json </dev/null 2>/dev/null | jq -c .`, y solo cuando `resume=1`. `jq -c` asegura que el JSON quede en una sola línea; `jq` y `timeout` ya son programas remotos obligatorios; con `timeout 5`, un `claude agents` colgado deja `:background` en nil en lugar de agotar el tope de 10 s del preflight. El plist del preflight gana `:background` (id corto o nil). Alternativa descartada: filtrar con `jq` dentro del script, porque daría dos implementaciones del filtro, una en local y otra en remoto.
   - En local, `claude agents --json` se ejecuta con `make-process` y un tope de 5 s. Si se pasa del tope, sale con código distinto de 0 o no hay `claude`, se toma como "sin segundo plano".

4. **Fallar abierto en la detección, cerrado en la parada.** Si la consulta no está disponible (un `claude` antiguo sin `agents`, un fallo o un JSON ilegible), se retoma como hoy. En ese caso Claude Code sigue rechazando el `--resume` con su propio mensaje, que es el comportamiento actual, así que no se empeora nada. Si el usuario acepta detener la sesión y la parada no se confirma, se da un `user-error` y no se lanza nada, para no abrir una terminal que morirá al momento.

5. **Parada y confirmación.**
   - En remoto, un segundo `ssh` síncrono con tope de 15 s, como `claude-manager-core--end-orphan`, ejecuta un script que hace `claude stop <id>` y comprueba cada 0,2 s, hasta 10 s, si el `sessionId` sigue en `claude agents --json` (con `jq -e`). Sale con 0 si desapareció y con 1 si no. Si `claude agents` falla o su salida no es JSON durante la espera, esa comprobación cuenta como "sigue": la parada se confirma solo con una lista leída que ya no la contiene. El id va entre comillas POSIX y ya llega validado por la decisión 3. El script recibe también la ruta de `timeout` del preflight: `claude stop` va con `timeout 5`, cada `claude agents` de la espera con `timeout 3`, y el script entero corre bajo `timeout 14` (`exec timeout 14 sh -c …`), que termina todo su grupo de procesos; los `timeout` internos llevan `--foreground` para quedarse en ese grupo (sin la opción, el `timeout` de GNU crea su propio grupo y su hijo sobrevive al exterior). `--foreground` existe en GNU coreutils y en el `timeout` BSD de macOS (`/usr/bin/timeout`, comprobado en `mac` el 2026-12-15); un `timeout` sin esa opción hace fallar la parada, con el error de "no se pudo detener". Así acaba por sí mismo antes del tope de 15 s del `ssh` y no deja procesos vivos en el host aunque `claude` se cuelgue; un final por `timeout` (124) cuenta como fallo.
   - En local se hace lo mismo desde Elisp: `claude stop` con tope de 5 s, y luego la consulta cada 0,5 s hasta 10 s, con la misma regla: una consulta fallida cuenta como "sigue".
   - Las dos esperas bloquean Emacs como mucho unos 15 s. Es aceptable porque es una orden interactiva del usuario, igual que el huérfano remoto de hoy, y no un handler de hooks.

6. **Orden con el huérfano remoto.** Primero se trata la sesión en segundo plano y después el huérfano. Si existieran los dos, cada uno tiene su propia pregunta. No se vuelve a ejecutar el preflight tras la parada, porque `:orphan` no depende de ella.

7. **Textos.**
   - Pregunta: `La conversación sigue en segundo plano (ID)[ en HOST]. ¿Detenerla y retomarla aquí? `
   - Rechazo: `La conversación sigue en segundo plano[ en HOST]: ábrela con «claude attach ID»`
   - Fallo: `No se pudo detener la sesión en segundo plano ID[ en HOST]`

8. **Opción `claude-manager-resume-stop-running`.** Es una `defcustom` en `claude-manager-core.el`, del grupo `claude-manager`, de tipo `(choice (const :tag "Preguntar" ask) (const :tag "Detener sin preguntar" t) (const :tag "No detener nunca" nil))`, con valor por defecto `ask`. Se consulta en un solo punto, que sustituye a cada `y-or-n-p` (segundo plano local y remoto, y huérfano remoto): `ask` pregunta como hasta ahora; `t` sigue como si la respuesta fuera sí; `nil` da el mismo `user-error` que al responder que no, sin preguntar. La parada y su fallo no cambian: con `t`, una parada que no se confirma sigue terminando en el `user-error` de fallo y no lanza nada. Un valor desconocido se trata como `ask`, porque es el único que no actúa sin el usuario. Alternativa descartada: dos opciones, una para segundo plano y otra para el huérfano; el usuario prefirió una sola porque en ambos casos la pregunta es la misma: detener lo que sigue en marcha para retomar aquí.

## Risks / Trade-offs

- [`claude agents --json` y `claude stop` son una interfaz de Claude Code sin compatibilidad garantizada] → Se leen como mejor esfuerzo (decisión 4). Los campos usados (`kind`, `sessionId`, `id`) se fijan en los tests del intérprete, para que un cambio de formato se note como "sin detección" y no como un fallo.
- [`claude agents` podría arrancar el daemon si no está en marcha] → No se observó: tardó 0,11 s y no apareció ningún proceso nuevo. Se vuelve a comprobar en la prueba manual.
- [Las entradas `blocked` sin `pid` podrían no impedir `--resume`, y entonces se pregunta sin necesidad] → El coste es una pregunta de más y una parada que conserva la conversación. Se comprueba en la prueba manual y, si no hace falta, se restringe en un cambio posterior.
- [Hay un preflight remoto un poco más lento y una salida más grande] → La consulta solo se hace con `resume=1` y añade unos 0,1 s. Con `--all` desactivado, la lista se queda pequeña.
