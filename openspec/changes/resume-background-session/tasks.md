# Tasks

## 1. Intérprete de `claude agents --json`

- [x] 1.1 Añadir la función pura que recibe el texto de `claude agents --json` y un UUID y devuelve el id corto de la primera entrada `kind: "background"` con ese `sessionId`, o nil (diseño, decisión 2 y 3). Verificar con tests unitarios que cubran: coincidencia; solo otras conversaciones; una entrada `interactive` con el mismo `sessionId`, que no cuenta; `state: "blocked"` con `pid: null`, que cuenta; un JSON inválido, que no es un array o está vacío; un id que no cumple `[A-Za-z0-9][A-Za-z0-9_-]{0,63}` (incluido `--all`), que se descarta; y dos entradas con el mismo `sessionId`, que devuelve la primera.

## 2. Retomar en local

- [x] 2.1 Añadir la consulta local `claude agents --json`, con `make-process` y un tope de 5 s, que devuelve nil si se pasa del tope, sale con código distinto de 0 o falla al arrancar. Verificar con tests que usen un `claude` stub en `test/bin`: una respuesta normal, una salida con código 1 y un stub que se cuelga y se corta en 5 s.
- [x] 2.2 Añadir la parada local: `claude stop <id>` con tope de 5 s y comprobación cada 0,5 s, hasta 10 s, de que la entrada desapareció; si no, `user-error` "No se pudo detener…". Verificar con tests de stub: un caso que desaparece tras la parada y otro que nunca desaparece, donde no se lanza nada.
- [x] 2.3 Integrar en `claude-manager-resume` la pregunta y la parada antes de `--resume` (textos en la decisión 7). Verificar con tests de core sobre el host fake los escenarios de `specs/session-panel/spec.md`: sí, no (`user-error` con `claude attach ID`, sin lanzar y la sesión sigue MUERTA), fallo de la parada y sin segundo plano (no se pregunta).

## 3. Retomar en remoto

- [x] 3.1 En el script del preflight, con `resume=1`, emitir `agents=<jq -c>` y añadir `:background` al plist a través del intérprete de 1.1. Verificar en `claude-manager-remote-preflight-test.el` con un stub remoto de `claude agents`: coincidencia, sin coincidencia, `agents` no soportado (`:background` nil, sin error) y que con `resume=0` no se consulta.
- [x] 3.2 Añadir el script de parada remota (`claude stop` y espera de hasta 10 s con `jq -e`; sale con 0 o 1) y su ejecución con un `ssh` limitado a 15 s. Verificar con tests del script bajo `sh` y `dash` con un `claude` stub (se detiene / no se detiene), como en `claude-manager-end-orphan-script-test.el`.
- [x] 3.3 Integrar en `claude-manager-core--resume-remote` la pregunta y la parada de la sesión en segundo plano antes de tratar el huérfano (decisión 6). Verificar con tests en `claude-manager-remote-core-test.el` los escenarios de `specs/remote-sessions/spec.md`, comprobando que sin segundo plano no se abre ningún `ssh` extra.
- [x] 3.4 Documentar en `README.md`, en la sección de retomar sesiones, el caso de la sesión en segundo plano y la pregunta para detenerla. Verificar que el texto coincide con los mensajes de la decisión 7.

- [x] 3.5 Acotar el script de parada remota con la ruta `:timeout` del preflight (decisión 5): `timeout 5` en `claude stop`, `timeout 3` en cada `claude agents` y `timeout 14` para el script entero. Verificar con tests del script bajo `dash` y `bash`: con `stop-hang` y con `agents-hang` sale con código distinto de 0 en menos de 15 s y no queda ningún proceso del stub vivo; los tests T21–T26 siguen en verde.

## 4. Verificación de conjunto

- [x] 4.1 Ejecutar `make compile`, `make lint` y `make test` dentro de `guix shell --pure -m manifest.scm` y verificar que pasan sin avisos.
- [x] 4.2 Prueba manual en `mac` con una sesión remota pasada a segundo plano: retomar y responder que no (sigue en marcha y el mensaje nombra `claude attach`), luego retomar y responder que sí (se detiene, se abre la terminal, llegan eventos al panel), y repetir con `claude-manager-resume-stop-running` en `t` (se detiene sin preguntar). Anotar si `claude agents` arrancó algún daemon y si una entrada `blocked` sin `pid` impedía `--resume` (riesgos del diseño), y que una parada colgada no deja procesos de `claude` en el host (`timeout --foreground`, decisión 5).
  - Resultado (2026-12-23, `mac`, Claude Code 2.1.357, Emacs aislado): **no pasa** (corregido en el grupo 6 y repetido en 6.8). `/background` crea una conversación con un `sessionId` nuevo, distinto del `claude-session-id` del panel, así que la detección no coincide: al retomar no se pregunta nada y se reabre la conversación antigua, sin lo hecho en segundo plano, mientras la copia sigue viva. El transcript antiguo sí lo enlaza: `{"type":"continued-in","sessionId":VIEJO,"continuedInSessionId":NUEVO}`.
  - Con el `claude-session-id` cambiado a mano al id nuevo, el resto funciona: con «no» sigue en marcha y el mensaje nombra `claude attach ID`; con «sí» y con la opción en `t` (sin preguntar) se detiene, se abre la terminal con los turnos hechos en segundo plano y llegan `UserPromptSubmit` y `Stop` al panel. El «sí» con eventos se probó sobre una entrada sin `pid`; sobre una con `pid` se confirmó la parada, pero no tenía turnos propios.
  - Una sesión pasada a segundo plano sin ningún turno propio no se puede retomar tras detenerla: `--resume` dice "No conversation found with session ID" y la terminal muere.
  - Una entrada `blocked` sin `pid` no impide `--resume` (probado con `claude -p --resume`): ahí la pregunta sobra.
  - `claude agents --json` no arrancó ningún daemon, tampoco con un `CLAUDE_CONFIG_DIR` vacío. Ya había uno en marcha con la configuración normal.
  - Paradas colgadas (stub en `mac`, con `stop` y con `agents` colgados): salida 124 a los 14 s y ningún proceso restante.

## 5. Opción para detener sin preguntar

- [x] 5.1 Añadir la `defcustom` `claude-manager-resume-stop-running` (decisión 8) y usarla en la confirmación del segundo plano (local y remoto) y del huérfano remoto. Verificar con tests de core sobre el host fake y el remoto fake, para cada caso (segundo plano local, segundo plano remoto, huérfano remoto): con `t` no hay pregunta, se detiene y se lanza; con `nil` no hay pregunta, sale el `user-error` de rechazo, no se detiene ni se lanza nada; con `ask` se conserva lo actual; con `t` y una parada que falla, `user-error` de fallo sin lanzar; un valor desconocido pregunta; y que el valor por defecto es `ask` y la opción está en el grupo `claude-manager`.
- [x] 5.2 Documentar la opción en `README.md`, en la sección de retomar sesiones, con sus tres valores. Verificar que los nombres y valores coinciden con la decisión 8.

## 6. Seguir la continuación de la conversación

- [x] 6.1 Añadir la función local que, dado un `claude-session-id`, devuelve la cadena de ids y el id que se retoma (decisión 9). Verificar con tests unitarios sobre transcripts de prueba: sin `continued-in`; una copia con turnos; una copia sin turnos o sin transcript, que retoma la anterior; dos saltos; turnos posteriores a `continued-in`, que la anulan; dos entradas `continued-in`, donde vale la última; un turno que cita el texto `"type":"continued-in"`; un `continuedInSessionId` que no es UUID; un ciclo; más de 10 saltos; líneas JSON rotas; transcript ausente; y `CLAUDE_CONFIG_DIR` definido.
- [x] 6.2 Usarla al retomar en local: detectar el segundo plano con cualquier id de la cadena, volver a calcular el id tras la parada, lanzar con él y guardarlo en el registro. Verificar con tests de core sobre el host fake los escenarios de "Retomar la continuación de una conversación local", y que tras un «no» o una parada fallida el id guardado no cambia.
- [x] 6.3 En el script del preflight, con `resume=1`, emitir `chain=` y `target=`, y validarlos como UUID al construir el plist. Verificar bajo `dash` y `bash` con los mismos casos que 6.1, que una respuesta no válida deja el id guardado y que con `resume=0` no se emite nada.
- [x] 6.4 Buscar el huérfano con todos los ids de la cadena y excluir los procesos de la sesión en segundo plano (decisión 6). Verificar con tests del preflight: un huérfano de la copia se detecta; el `pid` de una entrada `background` y un proceso con `--bg-pty-host` no cuentan; un huérfano real junto a una sesión en segundo plano sigue contando.
- [x] 6.5 Usar la cadena al retomar en remoto: el script de parada devuelve el id que se retoma, y ese id se lanza y se guarda. Verificar con tests del script y de `claude-manager-remote-core-test.el` los escenarios de "Retomar la continuación de una conversación remota", y que no se abre ningún `ssh` más que antes.
- [x] 6.6 Documentar en `README.md`, en la sección de retomar sesiones, que tras `/background` se retoma la continuación, y el caso sin turnos. Verificar que coincide con las specs.
- [x] 6.7 Ejecutar `nice -n 20 make compile`, `lint` y `test` dentro de `guix shell --pure -m manifest.scm` y verificar que pasan sin avisos.
- [x] 6.8 Repetir en `mac` la prueba 4.2 con `/background` y sin tocar el registro a mano: «no», «sí» y `t`, con un turno en la copia y sin ninguno, comprobando que llegan eventos al panel. Comprobar también si `/fork` escribe `continued-in`. Anotar el resultado y marcar 4.2 si todo pasa.
  - Resultado (2026-12-23, `mac`, Claude Code 2.1.357, Emacs aislado, sin tocar el registro a mano): **pasa**.
  - Copia sin turnos: pregunta por ella; con «no» sigue en marcha y el mensaje nombra `claude attach ID`; con «sí» se detiene y se abre la conversación anterior.
  - Copia con turnos hechos con `claude attach` (el id guardado seguía siendo el antiguo): con «sí» se detiene y se abre con esos turnos, el id nuevo queda guardado y llegan `UserPromptSubmit` y `Stop`.
  - Con `/background MENSAJE`, el hook de la copia llega a avisar al panel y el id guardado ya es el nuevo antes de retomar. «Sí» y la opción en `t` (sin preguntar) funcionan y llegan eventos.
  - `/fork` no escribe `continued-in`. Problema aparte, anterior a este cambio: la bifurcación hereda los hooks de la sesión, así que sus eventos cambian el `claude-session-id` y el título de la fila aunque el usuario siga en la original.

## Workflow follow-up

- Abrir un PR nuevo hacia `dev` con el grupo 6 cuando `reviewer` dé el visto bueno. Los grupos 1 a 5 ya están fusionados.
- Archivar el cambio cuando esté fusionado.
- Cambio aparte: los hooks que heredan las copias de `/fork` y `/background` cambian el `claude-session-id` de la fila. Tras `/fork` se retomaría la bifurcación (visto en 6.8); si una copia sin turnos emitiera un evento, se guardaría un id que no se puede retomar (deducido en la revisión, no observado).
- Diferencias menores entre la cadena local y la remota, aceptadas: un turno posterior a `continued-in` con texto que Emacs no puede decodificar, y un transcript sin salto de línea final.
