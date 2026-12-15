# Design

## Context

- `bin/claude-manager-hook` reduce el payload con `jq` a `hook_event_name`, `session_id`, `notification_type`, `reason` y `transcript_path`, y se lo pasa a Emacs en base64. En local el script se ejecuta desde el paquete. En remoto, su texto se embebe en el `--settings` **al lanzar** la sesión: una sesión que ya estaba viva conserva el script y la lista de eventos con que se lanzó.
- `claude-manager-state-next` es una función pura. Los eventos que no reconoce no cambian el estado. `claude-manager-events-apply` solo notifica a los suscriptores y redibuja cuando cambia el estado (o el id de Claude).
- El título se lee del final del transcript (64 KiB) en un idle timer después de `Stop`/`StopFailure`, y solo si la sesión no tiene nombre manual. En remoto se lee con `tail -c` por SSH, de forma asíncrona y con un timeout de 15 s.
- Verificado en `claude` 2.1.346 instalado:
  - El binario conoce `SubagentStart`, `SubagentStop`, `agent_id` y `permission_mode`.
  - En un transcript real, la última entrada `type: "assistant"` con `isSidechain: false` trae `message.usage` con `input_tokens`, `cache_creation_input_tokens`, `cache_read_input_tokens` y `output_tokens`, además de `message.model` y `requestedModel`.
  - Los transcripts de los subagentes van en archivos aparte (`<sesión>/subagents/agent-*.jsonl`).

## Goals / Non-Goals

**Goals:**
- Cuatro columnas nuevas sin agregar procesos ni lecturas de archivo por evento: la herramienta y los subagentes salen del payload del hook, y el contexto se lee en la misma lectura que ya se hace para el título.
- No bloquear Emacs. En el handler del hook solo hay asignaciones en memoria.

**Non-Goals:**
- Persistir herramienta, subagentes o contexto. El formato del registro no cambia.
- Columnas configurables o seleccionables por el usuario.
- Contar tokens acumulados o calcular costo.
- Contar shells en segundo plano.

## Decisions

### D1. Campos nuevos de la sesión, solo en memoria
Se agregan `tool`, `subagents` (lista de `agent_id` activos) y `context` (porcentaje entero o nil) a `claude-manager-session`, igual que ya existe `lost-connection`. El registro no los escribe ni los lee.
*Alternativa descartada:* persistir `context`. Obliga a versionar el formato del registro para un dato que queda obsoleto en cuanto la sesión se retoma.

### D2. Herramienta: el último `PreToolUse`, borrado por el fin del turno
- `PreToolUse` asigna `tool_name`. `PermissionRequest` también lo asigna cuando trae `tool_name`, para cubrir un permiso pedido sin un `PreToolUse` visto antes.
- `UserPromptSubmit`, `Stop`, `StopFailure`, `Interrupt`, `SessionEnd` y la muerte del proceso lo borran.
- El panel solo lo muestra en TRABAJANDO y NECESITA-PERMISO, así un estado inconsistente nunca muestra una herramienta en ESPERA.
- No se borra en `PostToolUse`: con herramientas en paralelo, el fin de una borraría la que sigue corriendo, y la columna parpadearía entre llamadas.
- Las herramientas de los subagentes también disparan `PreToolUse` (llegan con `agent_id`) y también se muestran: es lo que la sesión está haciendo.

### D3. Subagentes: conjunto de `agent_id`
- `SubagentStart` agrega el `agent_id` al conjunto y `SubagentStop` lo quita. Lo que se muestra es la cantidad de ids.
- Un conjunto, y no un contador, hace que un evento duplicado no cuente dos veces y que un `Stop` sin su `Start` no deje el valor negativo. Esto cumple la regla de entrega al menos una vez: el efecto es idempotente.
- Un evento sin `agent_id` se ignora.
- El conjunto se vacía cuando muere el proceso y cuando cambia el id de la conversación (`/clear`, retomar otra conversación).
- Un evento que llega con la sesión MUERTA no cambia ni la herramienta ni los subagentes. Los hooks se entregan con un `emacsclient` desacoplado, así que pueden llegar después de la muerte del proceso. Decisión del usuario.
- Los dos eventos se agregan a `claude-manager-hooks--events` sin matcher. No cambian el estado, porque `claude-manager-state-next` cae en su rama por defecto.

### D4. Redibujar también sin cambio de estado
`claude-manager-events-apply` hoy redibuja solo si cambia el estado. Pasa a redibujar también si cambió alguno de los campos de D1, con el mismo `schedule-redraw` diferido y coalescido. Los suscriptores de `session-event-functions` no cambian: siguen notificándose solo cuando cambia el estado o el id.

### D5. Contexto: misma lectura que el título
- La lectura del final del transcript pasa a devolver el título **y** el último `usage` principal, es decir, de la última entrada `assistant` con `isSidechain` distinto de `true`.
- Contexto = `input_tokens + cache_creation_input_tokens + cache_read_input_tokens`. `output_tokens` no se suma: entra en la ventana del turno siguiente como parte del input.
- Porcentaje = `round(100 * contexto / ventana)`, acotado entre 0 y 100.
- La lectura se programa en cada `Stop`/`StopFailure`, también con nombre manual. En ese caso se ignora el título y se usa el contexto.
- **Ventana y filtrado (revisado tras la prueba manual).** En una sesión real de `mac`, Claude Code escribió un `attachment` de unos 100 KB después de la última respuesta del asistente. Con una ventana de 64 KiB esa respuesta quedaba fuera y Ctx se quedaba en `—`. Por eso, decisión del usuario:
  - La ventana pasa a los últimos **2 MiB** del transcript.
  - Solo interesan las líneas que contienen `"type":"assistant"` o `"type":"ai-title"`; las demás (adjuntos, `system`, etc.) se descartan sin parsear. Basta con que el texto aparezca en la línea: el JSON se valida después, así que un falso positivo no hace daño.
  - **Remoto:** una sola llamada SSH con el mismo timeout, y el filtrado ocurre en el host. El comando ejecuta dos filtros seguidos, uno por tipo, primero el de `assistant` y al final el de `ai-title`:
    - `tail -c 2097152 PATH | LC_ALL=C grep -a '"type":"assistant"' | tail -n 200`
    - `tail -c 2097152 PATH | LC_ALL=C grep -a '"type":"ai-title"' | tail -n 1`

    Cada tipo tiene su propio límite. Con uno solo compartido, las líneas `progress` de los subagentes (que anidan `"type":"assistant"`) podrían dejar fuera el título o el uso principal. El título va al final: si la salida llena la ventana completa, la regla de descartar la primera línea solo puede quitar la línea de `assistant` más antigua y nunca el título. Aparte de eso, el orden no importa, porque título y uso se buscan por separado. `LC_ALL=C` y `-a` hacen que grep trate el archivo como bytes, así que una primera línea cortada a mitad de un carácter UTF-8 no lo hace callar el resto; esto importa en macOS (grep BSD) y en GNU grep antiguo. Sigue habiendo a lo sumo una lectura en vuelo por sesión.
  - **Local:** se leen los últimos 2 MiB y se recorren las líneas desde el final. Solo se parsean como JSON las que contienen esos textos, y se para al tener título y uso.
  - La primera línea de la ventana se descarta si la ventana empieza a mitad de línea, igual que antes.
  - Depende de que Claude Code escriba el JSON sin espacios (`"type":"assistant"`). Si eso cambia, no se encuentra nada y se conserva el último valor, igual que cualquier otro fallo de mejor esfuerzo.
- Se saltan las entradas con `message.model` igual a `"<synthetic>"`. Claude Code las escribe tras un error de la API, con todos los tokens en 0; contarlas haría bajar Ctx a 0% después de un turno fallido. Decisión del usuario.
- Si no hay `usage` en los últimos 2 MiB o la lectura falla, `context` conserva su valor.
*Alternativa descartada:* leer el transcript en cada `PostToolUse` para un valor más fresco. Hace una lectura de archivo o un viaje por SSH por cada herramienta, a cambio de poco.

### D6. Ventana de contexto configurable
`defcustom claude-manager-context-windows`: una lista de pares `(REGEXP . TOKENS)` que se compara contra `requestedModel` y, si no hay, contra `message.model`; gana la primera coincidencia. Valor por defecto: `(("\\[1m\\]" . 1000000))`, más `claude-manager-context-window-default` = 200000.
Es configurable porque el tamaño de la ventana no aparece en el transcript y cambia con cada modelo.

### D7. Host
Se deriva de `dir` al dibujar, sin estado nuevo: `claude-manager-remote--parse` da `:host` en las sesiones remotas, y `local` en las demás. Si el parseo falla en una ruta guardada, se muestra `?` y el panel no se rompe.

### D8. Compatibilidad del payload
El campo `tool_name` o `agent_id` ausente es nil y no hace nada. Así siguen funcionando:
- las sesiones remotas lanzadas antes de actualizar, que usan el script viejo embebido y no envían `SubagentStart`/`SubagentStop`;
- las sesiones locales vivas, cuyo `--settings` no incluye los eventos nuevos.

Esas sesiones simplemente no muestran subagentes hasta que se retoman.

### D9. Columnas
`tabulated-list-format` pasa a ser: Estado 12, Nombre 30, Tags 20, Tiempo 6, Herr. 10, Sub 3, Ctx 4, Host 10.
- El contexto se muestra como `NN%` o `—`.
- Los subagentes como número, o vacío cuando son cero.

## Risks / Trade-offs

- [El formato del transcript (`usage`, `isSidechain`, `requestedModel`) es interno y puede cambiar] → Lectura de mejor esfuerzo, con un valor de respaldo (último conocido o `—`) y tests con fixtures reales.
- [Si la ventana configurada es incorrecta, el porcentaje engaña] → El valor está en un `defcustom` documentado en el README.
- [Si se pierde un `SubagentStop`, la fila queda con 1 subagente de más hasta que el proceso muere o cambia la conversación] → Se acepta. Agregar una expiración por tiempo complicaría el diseño sin un caso real que la pida.
- [Un `PreToolUse` por cada herramienta implica un redibujado por cada una] → Ya están coalescidos por `schedule-redraw`, así que no hay costo nuevo relevante.
- [Ocho columnas no caben en ventanas angostas] → El nombre es la columna más ancha y `tabulated-list` lo trunca. Hacer las columnas configurables queda fuera de este cambio.

## Migration Plan

No hay migración de datos. Al actualizar, las sesiones vivas se comportan así (D8):
- Todas muestran el contexto desde su próximo `Stop`, el host de inmediato y los subagentes recién cuando se relanzan.
- Las locales muestran la herramienta de inmediato, porque ejecutan el script desde el paquete.
- Las remotas muestran la herramienta recién cuando se retoman, porque llevan el script viejo embebido. Para volver atrás basta con revertir el commit, porque el registro no cambia.
