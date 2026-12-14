# Design

## Context

Ver `proposal.md` (Why) y `specs/session-panel/spec.md` (requisitos). El repositorio está vacío; este cambio crea el paquete desde cero.

Hechos verificados que condicionan el diseño (CLI `claude` 2.1.346 y `claude-code.el` en su rama principal, revisados el 2026-12-14):

- `claude` acepta `--session-id <uuid>`, `--settings <archivo-o-json>`, `-n/--name <nombre>` y `-r/--resume <id-o-nombre>`.
- `claude-code.el` ejecuta `claude` en eat, vterm o ghostel como proceso asíncrono, y acepta argumentos extra en `claude-code-program-switches`. Además exporta `CLAUDE_BUFFER_NAME` al entorno del proceso y expone `claude-code-event-hook`, que se alimenta vía `emacsclient --eval` desde su script `bin/claude-code-hook-wrapper`.
- Ese wrapper llama a `emacsclient` de forma **sincrónica**: Claude espera la respuesta. Además, si estuviera configurado globalmente, también dispararía desde sesiones fuera de Emacs, con `CLAUDE_BUFFER_NAME` vacío.
- Los transcripts `~/.claude/projects/<proyecto>/<session-id>.jsonl` contienen entradas `{"type":"ai-title","aiTitle":"..."}`. Es un formato interno, no documentado.
- Bloqueos menores de `claude-code.el`: `sleep-for 0.1` al lanzar y `sit-for 0.1` al enviar comandos.

## Goals / Non-Goals

**Goals:**
- Que el estado de cada sesión dependa de eventos explícitos de Claude Code, no de interpretar el texto de la terminal.
- Que la identidad de la sesión se conozca desde el lanzamiento, sin tener que reconciliarla después.
- Que el único acoplamiento a formatos internos de Claude Code sea opcional y degrade sin errores.

**Non-Goals:**
- Reimplementar la terminal o el envío de texto a Claude (lo hace `claude-code.el`).
- Soportar varias instancias de Emacs compartiendo el mismo registro.
- Medir o mostrar consumo de tokens o costo.

## Decisions

### D1. Hospedaje detrás de una interfaz; canal de eventos propio
El código del panel no nombra ningún símbolo de `claude-code.el`. Habla con una **interfaz de hospedaje** de cinco operaciones, definida con `cl-defgeneric` y despachada sobre un objeto backend:

| Operación | Contrato |
|---|---|
| `start (backend id dir args)` | Lanza `claude` en una terminal en `dir`, con `args` (incluidos `--session-id` o `--resume`, `--settings` y `--name`). Devuelve un handle. |
| `buffer (handle)` | El buffer de terminal a mostrar, o nil si ya no existe. |
| `live-p (handle)` | Si el proceso de `claude` sigue vivo. |
| `kill (handle)` | Termina el proceso. Es idempotente. |
| `on-exit (handle fn)` | Registra `fn`, que se llama una vez cuando el proceso termina por cualquier causa. |

Implementaciones previstas:
- `claude-code.el`: la de producción, en un único archivo adaptador.
- Un backend **falso**, para tests: un proceso que reproduce eventos de fixtures.
- Más adelante, opcionalmente, una propia (`make-process` con eat o vterm).

El **canal de eventos no pasa por el backend**. Los hooks que inyectamos (D3) ejecutan un script propio que reenvía el payload a Emacs. El estado depende solo de ese canal y de `on-exit`, así que cambiar de backend no toca la máquina de estados.
- *Alternativa A*: usar `claude-code-event-hook` y el wrapper de `claude-code.el`. Se descarta porque acopla el estado al backend y porque ese wrapper espera la respuesta de Emacs de forma sincrónica.
- *Alternativa B*: terminal propia desde el inicio. Se descarta por ahora porque duplica trabajo resuelto (scroll, bell, backends). La interfaz deja esa puerta abierta.
- *Por qué una interfaz con un solo backend real*: el backend falso es una segunda implementación inmediata, y permite los tests de integración sin `claude` real ni consumo de la suscripción.

### D2. Identidad: id propio de Emacs; `session_id` de Claude como dato
Cada sesión tiene un **id de Emacs** (UUIDv4 generado al crearla), que es la clave del registro y del panel y nunca cambia. Al crear, el mismo valor se pasa como `--session-id`. Además se guarda `:claude-session-id`, el último `session_id` visto en los payloads, que es el que usa `--resume`.

El comando de hook de cada sesión lleva el id de Emacs como argumento (`claude-manager-hook <id-emacs>`). Los eventos se asocian por ese id, no por el `session_id` del payload.

Motivo: `/clear` envía `SessionEnd` con `reason: "clear"` y sigue en el mismo proceso con otro `session_id`. Con el `session_id` como clave, la fila se vería MUERTA con el proceso vivo. Por eso `SessionEnd` no cambia el estado (D4); el `:claude-session-id` se actualiza con el siguiente evento.
- *Alternativa*: usar el `session_id` de Claude como clave. Se descarta por `/clear`.
- *Sin verificar*: que `--resume <id>` mantenga el mismo `session_id`. Con este diseño no hace falta, porque `:claude-session-id` se actualiza con lo que llegue. Se comprueba en la prueba manual 8.1.

### D3. Hooks inyectados por sesión con `--settings`, enviados por un script propio
Cada lanzamiento añade `--settings <json>` con hooks para los eventos que usa D4. Cada hook ejecuta `claude-manager-hook` (un script del paquete), que lee el payload por stdin, lo recorta con `jq` a los campos que usa D4 (`hook_event_name`, `session_id`, `notification_type`, `reason`, `transcript_path`) y lo reenvía, codificado en base64 junto con el id de Emacs, con `emacsclient --no-wait --eval`. El recorte evita el límite de 128 KiB por argumento de Linux (los payloads de `PostToolUse` o `Write` pueden superarlo). El base64 evita que el contenido del payload llegue a evaluarse como Lisp. Claude no espera a Emacs. Si el servidor de Emacs no responde, el script termina con código 0 sin salida, para no alterar a Claude.
- **Dependencias verificadas antes de lanzar (revisión 2026-12-14)**: al crear o retomar una sesión, Emacs resuelve con `executable-find` las rutas absolutas de `claude`, `jq`, `emacsclient`, `base64` y `timeout`. Si falta alguna, se niega con un `user-error` que lista las que faltan y no lanza nada. Las rutas resueltas de `jq`, `emacsclient`, `base64` y `timeout` se pasan al script en el comando de hook, para que use exactamente esos binarios aunque el `PATH` de Claude difiera del de Emacs. Dentro del hook el script sigue fallando en silencio, para no romper la sesión de Claude. Si una ruta pasada deja de existir (por ejemplo tras `guix gc`), el script no recurre al `PATH`: esa sesión deja de actualizarse. Formato del comando: `<script> <id-emacs> <socket> <jq> <emacsclient> <base64> <timeout>`, cada argumento con `shell-quote-argument`; con solo 2 argumentos el script conserva la búsqueda en `PATH` (sesiones lanzadas antes de esta versión).
- *Alternativa a jq*: parsear en Elisp (`json-parse-string`, ya se usa al recibir). Se descarta para el transporte porque el payload completo no cabe en un argumento de `emacsclient` (límite de 128 KiB), y las alternativas (archivo temporal, socket propio con `socat`, `emacs --batch` por evento) añaden I/O, dependencias o latencia.
- **Verificado (S3)**: `emacsclient --no-wait` **sí se bloquea** mientras el Emacs servidor está ocupado. Cortarlo con un timeout pierde el evento. Por eso el script lanza `emacsclient` totalmente desacoplado (`</dev/null >/dev/null 2>&1 &`) y termina al instante; el evento llega cuando Emacs se libera. `emacsclient` va envuelto en `timeout 60` para no dejar procesos colgados: un evento que espere más de 60 s a un Emacs ocupado se pierde.
- *Alternativa*: hooks en `~/.claude/settings.json`. Se descarta porque viola el requisito de no tocar la configuración global y porque haría que las sesiones de tmux llamaran a Emacs.
- **Verificado (S2, 2026-12-14, `claude` 2.1.346)**: los hooks de `--settings` **se suman** a los de las demás fuentes; no las reemplazan. Se probó con un `.claude/settings.json` de proyecto como sustituto del global (mismo mecanismo de fusión), sin tocar el global. Ambos conjuntos se ejecutaron para `SessionStart`.
- **Verificado (S2)**: el `session_id` de todos los payloads coincide con el `--session-id` pasado al lanzar.

### D4. Máquina de estados

Eventos verificados en el spike S1 (2026-12-14, `claude` 2.1.346). Los fixtures están en `test/fixtures/hooks/`.

| Evento | Estado resultante | Observado |
|---|---|---|
| `UserPromptSubmit` | TRABAJANDO | al enviar un prompt |
| `PreToolUse`, `PostToolUse`, `PostToolUseFailure` | TRABAJANDO | `PreToolUse` llega **antes** del diálogo de permiso; `PostToolUse` es la única señal tras **aprobar** |
| `PermissionRequest` | NECESITA-PERMISO | inmediato al mostrarse el diálogo |
| `Notification` con `notification_type: "permission_prompt"` | NECESITA-PERMISO | respaldo: llega unos 6 s tarde, pero cubre pedidos que `PermissionRequest` no emite (red en sandbox, según la documentación) |
| `Notification` de otro tipo (`idle_prompt`, etc.) | sin cambio | — |
| `Stop`, `StopFailure` | TERMINÓ | fin del turno (`StopFailure` = error de la API) |
| `Interrupt` (`reason: "permission_denied"` o `"stop"`) | ESPERA | al **rechazar** un permiso o pulsar Esc no llega `Stop`: sin este evento la sesión quedaría TRABAJANDO para siempre |
| `SessionEnd` | sin cambio | se emite con `/exit` (`prompt_input_exit`), con `/clear` (`clear`) y posiblemente con `/resume` dentro de la sesión, que dejan el proceso vivo. Revisión 2026-12-14: tratarlo como MUERTA dejaba filas muertas con el proceso vivo |
| visita del buffer en TERMINÓ | ESPERA | detectado con `window-buffer-change-functions` |
| el proceso termina (`on-exit` del backend) | MUERTA | **única** fuente de verdad para MUERTA |

```
                 UserPromptSubmit / Pre|PostToolUse*
  ESPERA -------------------------------------------> TRABAJANDO
    ^  ^  ^                                             |   |   ^
    |  |  |          Interrupt (Esc)                    |   |   | PostToolUse
    |  |  +---------------------------------------------+   |   | (aprobado)
    |  |                                                    |   |
    |  |  visita del buffer        Stop / StopFailure       |   |
    |  +------------------ TERMINO <------------------------+   |
    |                                                           |
    |       Interrupt (permiso rechazado)       PermissionRequest
    +------------------------------------- NECESITA-PERMISO <---+

  cualquier estado vivo --(on-exit)--> MUERTA --(retomar)--> ESPERA
```

- **El estado resultante depende solo del evento, desde cualquier estado vivo** (la tabla manda; las flechas del diagrama son los casos habituales). Así, un evento perdido se corrige con el siguiente. Excepciones: la visita solo actúa en TERMINÓ, y los `Notification` que no son de permiso no cambian nada.
- `Interrupt` con un `reason` desconocido pasa a ESPERA. `SessionEnd` no cambia el estado, sea cual sea su `reason`.
- Un evento desconocido no cambia el estado. Un evento de una sesión MUERTA se ignora.
- Si llega `Stop` o `StopFailure` mientras el buffer de la sesión está en la **ventana seleccionada**, el estado pasa directo a ESPERA. Seleccionar una ventana que ya muestra el buffer cuenta como visita (`window-selection-change-functions` además de `window-buffer-change-functions`).
- `Notification` de inactividad no se pudo capturar en el spike (no llegó en 120 s tras un turno interrumpido). No afecta al diseño porque no cambia el estado.

### D5. Handler del hook: O(1) y diferido
El handler valida el payload, actualiza el estado en memoria y agenda **un** redibujado con `run-with-timer 0`, que se reagenda si ya hay uno pendiente. No hace I/O, no lee transcripts, no guarda el registro y no redibuja dentro del hook: cualquier guardado que dispare un evento (por ejemplo, un `session_id` nuevo de Claude) se agenda con un timer. Responde `nil` de inmediato. Con esto se cumple el límite de 50 ms del spec, porque el trabajo pesado queda fuera del hook.

Esta es la frontera de entrada externa: se decodifica el base64, el JSON se valida contra los campos esperados (`hook_event_name` y `session_id` como strings) y el id de Emacs debe coincidir con una sesión registrada. Los eventos que no cumplen se descartan sin errores.

### D6. Nombre automático: lectura perezosa del transcript
Tras un evento `Stop` de una sesión sin nombre manual, un timer en idle lee hacia atrás el final del transcript (como máximo 64 KiB) buscando la última entrada `ai-title`. Si falla por archivo ausente, JSON inválido o campo inexistente, se conserva el nombre actual sin errores visibles. Si hay nombre manual, se pasa con `--name` al retomar. El último título leído se guarda en el registro (`:title`), así que tras reiniciar Emacs la fila conserva el nombre automático. Renombrar con texto vacío borra el nombre manual y vuelve al automático.

**Verificado (S3, 2026-12-14, `claude` 2.1.346)**: la entrada `ai-title` ya está en el transcript al llegar el `Stop` del **primer** turno, y en las dos sesiones observadas se repitió con el mismo valor en el segundo turno. No se observó que cambiara.

### D7. Tags con `project.el`
Se usa `project-current` sobre el directorio de lanzamiento. El tag de proyecto es el nombre del directorio raíz; si el directorio de lanzamiento es distinto, se añade su nombre. Sin proyecto, el tag es solo el nombre del directorio. Los tags se calculan una sola vez, al crear la sesión, y luego solo cambian por edición del usuario.

### D8. Registro persistente
Se guarda en un archivo `.eld` (`prin1` de una lista de plists) en `(locate-user-emacs-file "claude-manager/sessions.eld")`.
- Formato: `(:version 1 :sessions (( :id "uuid" :claude-session-id "uuid" :dir "..." :name "..."|nil :title "..."|nil :tags (...) :created <tiempo>) ...))`. `:id` es el id de Emacs (D2).
- **Compatibilidad**: lee solo `:version 1`. El archivo se lee con `read`, nunca se evalúa. Una versión desconocida, un archivo ilegible o con forma inesperada deja el panel vacío, avisa y **mueve el archivo** a `sessions.eld.bad-<fecha>` sin modificarlo; las escrituras siguientes crean un archivo nuevo. Un archivo de 0 bytes cuenta como vacío. Cada entrada se valida por tipo (`:id`, `:dir` y `:claude-session-id` strings; `:name` y `:title` string o nil; `:tags` lista de strings; `:created` número); una entrada inválida manda el archivo a cuarentena. Un error de lectura del sistema (por ejemplo, sin permisos) no es corrupción: se avisa con la causa y el archivo no se mueve. Mientras el archivo no se haya podido leer, los guardados se omiten con un aviso y las sesiones viven solo en memoria, para no sobrescribir el registro del usuario con uno vacío. Las claves desconocidas se ignoran al leer y se preservan al escribir.
- **Durabilidad**: escritura atómica (archivo temporal en el mismo directorio y `rename-file`). Se escribe solo cuando cambia algo persistente (crear, renombrar, editar tags, olvidar, nuevo título o nuevo `session_id` de Claude), no en cada evento de estado. El estado no se persiste: al arrancar Emacs, toda sesión registrada sin proceso vivo es MUERTA.
- *Alternativa*: SQLite (incluido desde Emacs 29). Se descarta por ser excesivo para decenas de filas con un solo escritor.

### D9. Panel: `tabulated-list-mode` + `transient`
Se usa `tabulated-list-mode` (incluido en Emacs) más `transient` para el menú `?`. Como la lista es plana, `magit-section` no aporta nada.

Textos: estados en español como en el spec (`PERMISO`, `TERMINÓ`, `TRABAJANDO`, `ESPERA`, `MUERTA`); tiempo como `10s`, `5m`, `2h`, `3d`; tags separados por espacio.

Teclas por defecto: `RET` abrir, `c` crear, `r` renombrar, `t` tags, `k` terminar, `x` olvidar, `R` retomar, `g` refrescar, `n`/`p` moverse, `?` menú.

El redibujado conserva la fila del cursor por id de sesión, no por posición, porque el orden cambia con los estados. Un timer de 1 s actualiza la columna de tiempo solo mientras el panel está visible; se arranca también al hacerse visible el panel por un cambio de ventana (por ejemplo `C-x b`), no solo al redibujar.

## Risks / Trade-offs

- [Dos eventos muy seguidos llegan desordenados, porque cada uno viaja en un `emacsclient` desacoplado] → Baja probabilidad; un `PostToolUse` tardío tras `Stop` dejaría la fila en TRABAJANDO hasta el siguiente evento. Documentado como limitación.
- [`/clear` y Emacs muere antes del siguiente prompt] → El id nuevo aún no está guardado y `R` retoma la conversación anterior. Documentado como limitación.
- [Claude Code añade o cambia eventos de hook] → La tabla de D4 es total y los eventos desconocidos no cambian el estado; los fixtures fijan los payloads verificados.
- [`--settings` reemplaza los hooks del usuario en lugar de sumarlos] → Spike S2 antes de implementar D3.
- [El formato `ai-title` cambia o desaparece] → D6 degrada al nombre del directorio. El panel no depende de él para funcionar.
- [Emacs ocupado (GC, comando sincrónico) demora los hooks] → El límite real es el del hilo principal de Emacs. D5 minimiza nuestro aporte, pero no podemos garantizar el tiempo de `emacsclient` si Emacs está ocupado por otra causa.
- [El servidor de Emacs no está activo] → Al crear la primera sesión, si este Emacs no tiene servidor, se arranca con `server-start` y se avisa con un mensaje. El comando de hook apunta al socket de **este** Emacs, no al socket por defecto.
- [Cambios de API en `claude-code.el`] → Solo el backend adaptador nombra sus símbolos (D1). El adaptador usa funciones **internas** de claude-code.el (`claude-code--start`, `claude-code--directory`, `claude-code--prompt-for-instance-name`, `claude-code--kill-buffer`, `claude-code--auto-mode-enabled`, `claude-code--finish`), porque la API pública siempre pregunta el nombre de instancia y usa la raíz del proyecto como directorio. Esto hace el acoplamiento frágil ante cualquier actualización. Fijamos una versión mínima probada; si se rompe, se reemplaza el backend sin tocar el resto.
- [`emacsclient --no-wait --eval` no se comporta como se espera] → Se verifica en 2.2. Plan B: `emacsclient --eval` con un timeout corto en el script.
- [Dos Emacs a la vez escriben el mismo registro] → Fuera de alcance (Non-Goals). El último que escribe gana.

## Migration Plan

No aplica: es un paquete nuevo y no migra datos. El rollback consiste en desinstalar el paquete y borrar `claude-manager/sessions.eld`. Como no se toca la configuración global de Claude Code, no queda nada más que revertir.

## Open Questions

- Versión mínima de Emacs (29 o 30). No cambia el diseño; se fija al empaquetar.
- Si `k` debe ofrecer también olvidar la sesión en un solo paso. Se puede ajustar sin cambiar el spec.
