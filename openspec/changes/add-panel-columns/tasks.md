# Tasks

## 1. Payload y eventos del hook

- [x] 1.1 Ampliar el filtro `jq` de `bin/claude-manager-hook` con `tool_name` y `agent_id`, omitidos cuando son nulos. Se verifica con un test en `test/claude-manager-hook-script-test.el` que comprueba que viajan cuando están y desaparecen cuando no.
- [x] 1.2 Agregar `SubagentStart` y `SubagentStop` a `claude-manager-hooks--events`, sin matcher. Se verifica con un test de `claude-manager-hooks-test.el` sobre el JSON de `--settings`, y con un test de estado: ninguno de los dos cambia el estado (D3).
- [x] 1.3 Parsear `tool_name` y `agent_id` en `claude-manager-events--parse` como `:tool-name` y `:agent-id`, solo si son strings. Se verifica con un test de `claude-manager-events-test.el` que también cubre un payload sin esos campos (D8).

## 2. Herramienta y subagentes en la sesión

- [x] 2.1 Agregar los campos `tool`, `subagents` y `context` a `claude-manager-session`, sin persistirlos. Se verifica con un test de `claude-manager-registry-test.el`: guardar y cargar una sesión con esos campos no los escribe, y el archivo es idéntico al actual.
- [x] 2.2 Mantener `tool` según D2. Se verifica con tests de `claude-manager-events-test.el` para: asignar en PreToolUse, cambiar de herramienta, conservarla en PermissionRequest y borrarla en UserPromptSubmit, Stop, StopFailure, Interrupt, SessionEnd y la muerte del proceso.
- [x] 2.3 Mantener `subagents` como conjunto de `agent_id` según D3: duplicado, Stop sin Start, evento sin `agent_id`, vaciado al morir el proceso y al cambiar el id de Claude. Se verifica con tests de `claude-manager-events-test.el`.
- [x] 2.4 Redibujar también cuando cambian `tool` o `subagents` sin que cambie el estado, sin notificar a `claude-manager-session-event-functions` (D4). Se verifica con un test que cuenta los redibujados y las notificaciones.

## 3. Contexto desde el transcript

- [x] 3.1 Agregar a `claude-manager-naming.el` un lector del último `usage` principal: ignora `isSidechain: true` y devuelve tokens y modelo. Se verifica con tests sobre fixtures en `test/fixtures/` que cubren: transcript real recortado, solo entradas de subagente, sin `usage`, línea truncada y archivo ausente.
- [x] 3.2 Agregar los `defcustom` `claude-manager-context-windows` y `claude-manager-context-window-default`, y la función de porcentaje (D5 y D6). Se verifica con tests de redondeo, tope en 100, coincidencia por `requestedModel` y respaldo a `message.model`.
- [x] 3.3 Programar la lectura en cada Stop/StopFailure también con nombre manual. Con nombre manual se ignora el título; si no se obtiene uso, se conserva `context`. Se verifica con tests de `claude-manager-core-test.el`.
- [x] 3.4 Hacer que la lectura remota parsee título y uso de la misma salida de `tail`, con a lo sumo una lectura en vuelo y el timeout actual. Se verifica con tests de `claude-manager-remote-core-test.el` usando el stub de ssh.

- [x] 3.5 Ampliar la ventana de lectura del transcript a 2 MiB, filtrando solo las líneas `"type":"assistant"` y `"type":"ai-title"`: en remoto con un `grep` por tipo en el host (título: última línea; uso: últimas 200), en local recorriendo la ventana desde el final (D5 revisado). Se verifica con tests que encuentran el uso detrás de más de 64 KiB de adjuntos, en local y por el stub de SSH, y que no lo encuentran antes de los 2 MiB.

## 4. Columnas del panel

- [x] 4.1 Agregar las columnas Herr., Sub, Ctx y Host (D9). La herramienta solo aparece en TRABAJANDO y NECESITA-PERMISO; Sub queda vacío con 0; Ctx muestra `NN%` o `—`; Host muestra `local`, el host o `?`. Se verifica con tests de `claude-manager-panel-test.el` y `claude-manager-remote-panel-test.el` que cubren los escenarios del spec.
- [x] 4.2 Documentar en `README.md` las columnas nuevas, los `defcustom` de ventana de contexto y la limitación de las sesiones lanzadas antes de actualizar. Se verifica con la revisión del diff del README.

## 5. Integración

- [ ] 5.1 Correr `make test` y dejarlo en verde. Probar a mano en Emacs con una sesión local real que use una herramienta y lance un subagente, y observar Herr., Sub y Ctx. Registrar el resultado en el PR.
