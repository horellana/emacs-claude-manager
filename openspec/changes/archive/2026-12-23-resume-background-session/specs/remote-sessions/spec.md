# Spec Delta

## MODIFIED Requirements

### Requirement: Retomar una sesión remota
El usuario SHALL poder retomar una sesión remota MUERTA, lo que relanza Claude Code en el mismo host y directorio sobre la misma conversación. Si en el host remoto sigue vivo un proceso de Claude Code de esa misma conversación, el sistema MUST NOT lanzar un segundo proceso sin antes terminar ese. Según la opción `claude-manager-resume-stop-running`, SHALL ofrecer al usuario terminarlo y retomar (`ask`, por defecto), terminarlo sin preguntar (`t`) o no terminarlo nunca (`nil`).

#### Scenario: Retomar tras un corte
- **GIVEN** una sesión remota MUERTA por pérdida de conexión, sin proceso de Claude Code vivo en el remoto
- **WHEN** el usuario la retoma
- **THEN** se abre una terminal con la misma conversación en el mismo host y directorio
- **AND** la fila conserva su nombre y sus tags y pasa a ESPERA

#### Scenario: La conversación sigue viva en el remoto
- **GIVEN** una sesión remota MUERTA cuyo proceso de Claude Code sigue ejecutándose en el host remoto
- **WHEN** el usuario la retoma
- **THEN** el sistema pregunta si terminar el proceso remoto de esa conversación para retomarla

#### Scenario: El usuario rechaza terminar el proceso remoto
- **GIVEN** una sesión remota MUERTA cuyo proceso de Claude Code sigue ejecutándose en el host remoto
- **WHEN** el usuario la retoma y responde que no a la pregunta
- **THEN** el sistema muestra un mensaje que dice que la conversación sigue activa en el host
- **AND** no se lanza un segundo proceso, el proceso remoto sigue vivo y la sesión sigue MUERTA

#### Scenario: El usuario acepta terminar el proceso remoto
- **GIVEN** una sesión remota MUERTA cuyo proceso de Claude Code sigue ejecutándose en el host remoto
- **WHEN** el usuario la retoma y responde que sí a la pregunta
- **THEN** el proceso remoto anterior de esa conversación termina antes de lanzar el nuevo

#### Scenario: El proceso remoto no termina
- **GIVEN** el usuario aceptó terminar el proceso remoto de una conversación
- **WHEN** ese proceso sigue vivo tras el tiempo límite de terminación
- **THEN** el sistema muestra un error que lo dice, no lanza un segundo proceso y la sesión sigue MUERTA

#### Scenario: Terminar el proceso remoto sin preguntar
- **GIVEN** la opción `claude-manager-resume-stop-running` vale `t` y una sesión remota MUERTA cuyo proceso de Claude Code sigue ejecutándose en el host remoto
- **WHEN** el usuario la retoma
- **THEN** no se pregunta nada, el proceso remoto anterior termina y después se lanza el nuevo

#### Scenario: No terminar nunca el proceso remoto
- **GIVEN** la opción `claude-manager-resume-stop-running` vale `nil` y una sesión remota MUERTA cuyo proceso de Claude Code sigue ejecutándose en el host remoto
- **WHEN** el usuario la retoma
- **THEN** no se pregunta nada y el sistema muestra un mensaje que dice que la conversación sigue activa en el host
- **AND** no se lanza un segundo proceso, el proceso remoto sigue vivo y la sesión sigue MUERTA

## ADDED Requirements

### Requirement: Retomar una sesión remota que sigue en segundo plano
Si en el host remoto la conversación de una sesión MUERTA está en una sesión en segundo plano de Claude Code, el sistema MUST NOT lanzar Claude Code sobre ella sin antes detenerla. Según la opción `claude-manager-resume-stop-running`, SHALL ofrecer detenerla (`ask`), detenerla sin preguntar (`t`) o no detenerla (`nil`). La comprobación no abre conexiones ssh adicionales cuando no hay sesión en segundo plano.

#### Scenario: La conversación está en segundo plano en el remoto
- **GIVEN** una sesión remota MUERTA cuya conversación está en una sesión en segundo plano de Claude Code con id corto `51fa75a2` en el host
- **WHEN** el usuario la retoma
- **THEN** el sistema pregunta si detener la sesión en segundo plano `51fa75a2` para retomarla aquí

#### Scenario: El usuario rechaza detener la sesión en segundo plano
- **GIVEN** una sesión remota MUERTA cuya conversación está en una sesión en segundo plano con id corto `51fa75a2` en el host
- **WHEN** el usuario la retoma y responde que no
- **THEN** el sistema muestra un mensaje que dice que la conversación sigue en segundo plano en el host y que se abre con `claude attach 51fa75a2`
- **AND** no se lanza Claude Code, la sesión en segundo plano sigue en marcha y la sesión sigue MUERTA

#### Scenario: El usuario acepta detener la sesión en segundo plano
- **GIVEN** una sesión remota MUERTA cuya conversación está en una sesión en segundo plano en el host
- **WHEN** el usuario la retoma y responde que sí
- **THEN** la sesión en segundo plano se detiene antes de lanzar Claude Code
- **AND** se abre una terminal con la misma conversación y la sesión pasa a ESPERA

#### Scenario: Detener la sesión en segundo plano remota sin preguntar
- **GIVEN** la opción `claude-manager-resume-stop-running` vale `t` y una sesión remota MUERTA cuya conversación está en una sesión en segundo plano en el host
- **WHEN** el usuario la retoma
- **THEN** no se pregunta nada, la sesión en segundo plano se detiene y después se abre una terminal con la misma conversación

#### Scenario: No detener nunca la sesión en segundo plano remota
- **GIVEN** la opción `claude-manager-resume-stop-running` vale `nil` y una sesión remota MUERTA cuya conversación está en una sesión en segundo plano con id corto `51fa75a2` en el host
- **WHEN** el usuario la retoma
- **THEN** no se pregunta nada y el sistema muestra el mensaje que dice que la conversación sigue en segundo plano en el host y que se abre con `claude attach 51fa75a2`
- **AND** no se lanza Claude Code, la sesión en segundo plano sigue en marcha y la sesión sigue MUERTA

#### Scenario: La sesión en segundo plano no se detiene
- **GIVEN** una sesión remota MUERTA cuya conversación está en una sesión en segundo plano que no se detiene en 10 segundos
- **WHEN** el usuario la retoma y acepta detenerla
- **THEN** el sistema muestra un mensaje que dice que no pudo detenerla
- **AND** no se lanza Claude Code y la sesión sigue MUERTA

#### Scenario: Otra conversación en segundo plano
- **GIVEN** una sesión remota MUERTA y, en el host, sesiones en segundo plano solo de otras conversaciones
- **WHEN** el usuario la retoma
- **THEN** no se pregunta nada y la sesión se retoma como siempre

#### Scenario: Claude Code no informa de sesiones en segundo plano
- **GIVEN** un host cuyo Claude Code no admite `claude agents --json` o cuya respuesta no se puede leer
- **WHEN** el usuario retoma una sesión remota MUERTA
- **THEN** la sesión se retoma como antes de este cambio, sin error por esa causa

### Requirement: Retomar la continuación de una conversación remota
Si Claude Code continuó la conversación de una sesión remota MUERTA en otra conversación, como hace `/background`, el sistema SHALL tratar esa continuación como la conversación de la sesión: comprueba si sigue en segundo plano y es la que se retoma. Si la continuación no tiene ningún turno, SHALL retomarse la conversación anterior. La comprobación MUST NOT abrir conexiones ssh adicionales.

#### Scenario: La continuación sigue en segundo plano
- **GIVEN** una sesión remota que el usuario pasó a segundo plano con `/background`, cuya continuación sigue en marcha en el host con id corto `e39f6161`
- **WHEN** el usuario la retoma
- **THEN** el sistema pregunta si detener la sesión en segundo plano `e39f6161` para retomarla aquí

#### Scenario: Retomar con lo hecho en segundo plano
- **GIVEN** una sesión remota pasada a segundo plano con `/background`, en cuya continuación hubo al menos un turno
- **WHEN** el usuario la retoma y acepta detener la sesión en segundo plano
- **THEN** se abre una terminal con la conversación entera, incluido lo hecho en segundo plano
- **AND** la fila conserva su nombre y sus tags, y las siguientes veces que se retome parte de esa conversación

#### Scenario: La continuación ya terminó
- **GIVEN** una sesión remota MUERTA cuya continuación tiene turnos y ya no está en segundo plano
- **WHEN** el usuario la retoma
- **THEN** no se pregunta nada y se abre una terminal con la continuación

#### Scenario: La continuación no tiene turnos
- **GIVEN** una sesión remota pasada a segundo plano con `/background`, sin ningún turno en la continuación
- **WHEN** el usuario la retoma y acepta detener la sesión en segundo plano
- **THEN** la sesión en segundo plano se detiene y se abre una terminal con la conversación anterior

#### Scenario: Primer turno mientras la pregunta está abierta
- **GIVEN** la pregunta para detener una continuación que no tenía turnos al empezar a retomar
- **WHEN** la continuación completa su primer turno y después el usuario responde que sí
- **THEN** se abre una terminal con la continuación, incluido ese turno

#### Scenario: El usuario siguió en la conversación anterior
- **GIVEN** una sesión remota MUERTA cuya conversación tiene turnos posteriores a su paso a segundo plano
- **WHEN** el usuario la retoma
- **THEN** se retoma esa conversación y no la continuación

#### Scenario: El usuario rechaza detener la continuación
- **GIVEN** una sesión remota MUERTA cuya continuación sigue en segundo plano en el host
- **WHEN** el usuario la retoma y responde que no
- **THEN** no se lanza Claude Code, la continuación sigue en marcha y la sesión sigue MUERTA
- **AND** si la vuelve a retomar, el sistema pregunta otra vez

#### Scenario: Transcript ilegible
- **GIVEN** una sesión remota MUERTA cuyo transcript no existe o no se puede leer
- **WHEN** el usuario la retoma
- **THEN** se retoma la conversación guardada, sin error por esa causa

#### Scenario: Una sola pregunta por la misma sesión en segundo plano
- **GIVEN** una sesión remota MUERTA cuya única conversación viva en el host es una sesión en segundo plano que corre como `claude --session-id ID`
- **WHEN** el usuario la retoma y acepta detenerla
- **THEN** no se pregunta además por un proceso activo de la conversación
