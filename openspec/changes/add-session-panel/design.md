# Design

## Context

Ver `proposal.md` (Why) y `specs/session-panel/spec.md` (requisitos). El repositorio está vacío; este cambio crea el paquete desde cero.

Hechos verificados que condicionan el diseño (CLI `claude` 2.1.346 y `claude-code.el` en su rama principal, revisados el 2026-12-14):

- `claude` acepta `--session-id <uuid>`, `--settings <archivo-o-json>`, `-n/--name <nombre>` y `-r/--resume <id-o-nombre>`.
- `claude-code.el` ejecuta `claude` en eat, vterm o ghostel como proceso asíncrono. Exporta `CLAUDE_BUFFER_NAME` al entorno del proceso, acepta argumentos extra en `claude-code-program-switches` y expone `claude-code-event-hook`, que se alimenta vía `emacsclient --eval` desde su script `bin/claude-code-hook-wrapper`.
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

### D1. Hospedaje y canal: sobre `claude-code.el`
Lanzamos con las funciones de `claude-code.el` y nos suscribimos a `claude-code-event-hook`.
- *Alternativa*: terminal propia con `make-process` o vterm directo. Se descarta porque duplica trabajo resuelto (scroll, bell, backends) sin ganar nada en el problema real, que es el estado.
- *Costo*: dependemos de símbolos de `claude-code.el` (`claude-code-event-hook`, `claude-code-program-switches`, el formato de buffer-name). Se aíslan en un único módulo adaptador, que es el único que los nombra.

### D2. Identidad: uuid generado por Emacs con `--session-id`
Al crear una sesión, Emacs genera un UUIDv4 y lo pasa como `--session-id`. Ese uuid es la clave del registro, la del transcript y la de `--resume`.
- *Alternativa*: esperar el `session_id` del primer hook y asociarlo al buffer. Se descarta porque abre una ventana sin identidad y obliga a casar buffer con sesión a posteriori.

### D3. Hooks inyectados por sesión con `--settings`
Cada lanzamiento añade `--settings <json>` con hooks para `UserPromptSubmit`, `PreToolUse`, `Notification`, `Stop` y `SessionEnd`. Cada hook ejecuta el wrapper de `claude-code.el` con el tipo de evento.
- *Alternativa*: hooks en `~/.claude/settings.json`. Se descarta porque viola el requisito de no tocar la configuración global y porque haría que las sesiones de tmux llamaran a Emacs.
- Si el spike S2 muestra que `--settings` **reemplaza** los hooks del usuario en vez de sumarlos, hay que volver a decidir antes de seguir.

### D4. Máquina de estados

```
            UserPromptSubmit / PreToolUse
  ESPERA ---------------------------------> TRABAJANDO <------+
    ^  ^                                      |    |          | PreToolUse /
    |  |   visita del buffer       Stop       |    | Notification  UserPromptSubmit
    |  +---------------------- TERMINO <------+    | (permiso)  |
    |                                              v            |
    |                                        NECESITA-PERMISO --+
    |
  (retomar)                    SessionEnd o el proceso termina
  MUERTA <--------------------------------------- cualquier estado vivo
```

- El sentinel del proceso es la fuente de verdad para MUERTA. `SessionEnd` solo la anticipa.
- Un `Notification` que no sea de permiso (por ejemplo, de inactividad) no cambia el estado. El spike S1 confirma qué campo los distingue.
- La transición pasa de TERMINÓ a ESPERA cuando el buffer de la sesión se vuelve visible en una ventana, detectado con `window-buffer-change-functions`.

### D5. Handler del hook: O(1) y diferido
El handler valida el payload, actualiza el estado en memoria y agenda **un** redibujado con `run-with-timer 0`, que se reagenda si ya hay uno pendiente. No hace I/O, no lee transcripts y no redibuja dentro del hook. Responde `nil` de inmediato. Con esto se cumple el límite de 50 ms del spec, porque el trabajo pesado queda fuera del hook.

Esta es la frontera de entrada externa: el JSON del hook se valida contra los campos esperados (`hook_event_name`, `session_id`) y el `session_id` debe coincidir con una sesión registrada. Los eventos que no coinciden se descartan.

### D6. Nombre automático: lectura perezosa del transcript
Tras un evento `Stop` de una sesión sin nombre manual, un timer en idle lee hacia atrás el final del transcript (como máximo 64 KiB) buscando la última entrada `ai-title`. Si falla por archivo ausente, JSON inválido o campo inexistente, se conserva el nombre actual sin errores visibles. Si hay nombre manual, se pasa con `--name` al retomar.

### D7. Tags con `project.el`
Se usa `project-current` sobre el directorio de lanzamiento. El tag de proyecto es el nombre del directorio raíz; si el directorio de lanzamiento es distinto, se añade su nombre. Sin proyecto, el tag es solo el nombre del directorio. Los tags se calculan una sola vez, al crear la sesión, y luego solo cambian por edición del usuario.

### D8. Registro persistente
Se guarda en un archivo `.eld` (`prin1` de una lista de plists) en `(locate-user-emacs-file "claude-manager/sessions.eld")`.
- Formato: `(:version 1 :sessions (( :id "uuid" :dir "..." :name "..."|nil :tags (...) :created <tiempo>) ...))`.
- **Compatibilidad**: lee solo `:version 1`. Una versión desconocida o un archivo ilegible deja el panel vacío, avisa y **no** sobrescribe el archivo. Las claves desconocidas se ignoran al leer y se preservan al escribir.
- **Durabilidad**: escritura atómica (archivo temporal en el mismo directorio y `rename-file`). Se escribe solo cuando cambia algo persistente (crear, renombrar, editar tags, olvidar), no en cada evento de estado. El estado no se persiste: al arrancar Emacs, toda sesión registrada sin proceso vivo es MUERTA.
- *Alternativa*: SQLite (incluido desde Emacs 29). Se descarta por ser excesivo para decenas de filas con un solo escritor.

### D9. Panel: `tabulated-list-mode` + `transient`
Se usa `tabulated-list-mode` (incluido en Emacs) más `transient` para el menú `?`. Como la lista es plana, `magit-section` no aporta nada.

Teclas por defecto: `RET` abrir, `c` crear, `r` renombrar, `t` tags, `k` terminar, `x` olvidar, `R` retomar, `g` refrescar, `n`/`p` moverse, `?` menú.

El redibujado conserva la fila del cursor por id de sesión, no por posición, porque el orden cambia con los estados. Un timer de 1 s actualiza la columna de tiempo solo mientras el panel está visible.

## Risks / Trade-offs

- [`Notification` no distingue un pedido de permiso de la inactividad] → Spike S1. Plan B: tratar todo `Notification` como NECESITA-PERMISO y salir de ahí con el siguiente `PreToolUse` o `Stop`.
- [`--settings` reemplaza los hooks del usuario en lugar de sumarlos] → Spike S2 antes de implementar D3.
- [El formato `ai-title` cambia o desaparece] → D6 degrada al nombre del directorio. El panel no depende de él para funcionar.
- [Emacs ocupado (GC, comando sincrónico) demora los hooks] → El límite real es el del hilo principal de Emacs. D5 minimiza nuestro aporte, pero no podemos garantizar el tiempo de `emacsclient` si Emacs está ocupado por otra causa.
- [El servidor de Emacs no está activo] → El wrapper falla en silencio y no hay estados. Al crear la primera sesión se comprueba `server-running-p` y se avisa (o se arranca el servidor).
- [Cambios de API en `claude-code.el`] → Todos los símbolos ajenos quedan en un único módulo adaptador. Fijamos una versión mínima probada.
- [Dos Emacs a la vez escriben el mismo registro] → Fuera de alcance (Non-Goals). El último que escribe gana.

## Migration Plan

No aplica: es un paquete nuevo y no migra datos. El rollback consiste en desinstalar el paquete y borrar `claude-manager/sessions.eld`. Como no se toca la configuración global de Claude Code, no queda nada más que revertir.

## Open Questions

- Versión mínima de Emacs (29 o 30). No cambia el diseño; se fija al empaquetar.
- Si `k` debe ofrecer también olvidar la sesión en un solo paso. Se puede ajustar sin cambiar el spec.
