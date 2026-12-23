# Spec Delta

## ADDED Requirements

### Requirement: Retomar una sesión que sigue en segundo plano
Si la conversación de una sesión local MUERTA está en una sesión en segundo plano de Claude Code en esta máquina, el sistema MUST NOT lanzar Claude Code sobre ella sin antes detenerla. Según la opción `claude-manager-resume-stop-running`, SHALL ofrecer detenerla (`ask`), detenerla sin preguntar (`t`) o no detenerla (`nil`).

#### Scenario: La conversación está en segundo plano
- **GIVEN** una sesión local MUERTA cuya conversación está en una sesión en segundo plano de Claude Code con id corto `51fa75a2`
- **WHEN** el usuario la retoma desde el panel
- **THEN** el sistema pregunta si detener la sesión en segundo plano `51fa75a2` para retomarla aquí

#### Scenario: El usuario rechaza detenerla
- **GIVEN** una sesión local MUERTA cuya conversación está en una sesión en segundo plano con id corto `51fa75a2`
- **WHEN** el usuario la retoma y responde que no
- **THEN** el sistema muestra un mensaje que dice que la conversación sigue en segundo plano y que se abre con `claude attach 51fa75a2`
- **AND** no se lanza Claude Code, la sesión en segundo plano sigue en marcha y la sesión sigue MUERTA

#### Scenario: El usuario acepta detenerla
- **GIVEN** una sesión local MUERTA cuya conversación está en una sesión en segundo plano
- **WHEN** el usuario la retoma y responde que sí
- **THEN** la sesión en segundo plano se detiene antes de lanzar Claude Code
- **AND** se abre una terminal con la misma conversación, la fila conserva su nombre y sus tags y pasa a ESPERA

#### Scenario: Detenerla sin preguntar
- **GIVEN** la opción `claude-manager-resume-stop-running` vale `t` y una sesión local MUERTA cuya conversación está en una sesión en segundo plano
- **WHEN** el usuario la retoma
- **THEN** no se pregunta nada, la sesión en segundo plano se detiene y después se abre una terminal con la misma conversación

#### Scenario: No detenerla nunca
- **GIVEN** la opción `claude-manager-resume-stop-running` vale `nil` y una sesión local MUERTA cuya conversación está en una sesión en segundo plano con id corto `51fa75a2`
- **WHEN** el usuario la retoma
- **THEN** no se pregunta nada y el sistema muestra el mensaje que dice que la conversación sigue en segundo plano y que se abre con `claude attach 51fa75a2`
- **AND** no se lanza Claude Code, la sesión en segundo plano sigue en marcha y la sesión sigue MUERTA

#### Scenario: No se detiene a tiempo
- **GIVEN** una sesión local MUERTA cuya conversación está en una sesión en segundo plano que no se detiene en 10 segundos
- **WHEN** el usuario la retoma y acepta detenerla
- **THEN** el sistema muestra un mensaje que dice que no pudo detenerla
- **AND** no se lanza Claude Code y la sesión sigue MUERTA

#### Scenario: Sin sesión en segundo plano de esa conversación
- **GIVEN** una sesión local MUERTA y ninguna sesión en segundo plano de su conversación, o un `claude` que no informa de ellas
- **WHEN** el usuario la retoma
- **THEN** no se pregunta nada y la sesión se retoma como siempre

### Requirement: Retomar la continuación de una conversación local
Si Claude Code continuó la conversación de una sesión local MUERTA en otra conversación, como hace `/background`, el sistema SHALL tratar esa continuación como la conversación de la sesión: comprueba si sigue en segundo plano y es la que se retoma. Si la continuación no tiene ningún turno, SHALL retomarse la conversación anterior.

#### Scenario: La continuación sigue en segundo plano
- **GIVEN** una sesión local que el usuario pasó a segundo plano con `/background`, cuya continuación sigue en marcha con id corto `e39f6161`
- **WHEN** el usuario la retoma
- **THEN** el sistema pregunta si detener la sesión en segundo plano `e39f6161` para retomarla aquí

#### Scenario: Retomar con lo hecho en segundo plano
- **GIVEN** una sesión local pasada a segundo plano con `/background`, en cuya continuación hubo al menos un turno
- **WHEN** el usuario la retoma y acepta detener la sesión en segundo plano
- **THEN** se abre una terminal con la conversación entera, incluido lo hecho en segundo plano
- **AND** la fila conserva su nombre y sus tags, y las siguientes veces que se retome parte de esa conversación

#### Scenario: La continuación ya terminó
- **GIVEN** una sesión local MUERTA cuya continuación tiene turnos y ya no está en segundo plano
- **WHEN** el usuario la retoma
- **THEN** no se pregunta nada y se abre una terminal con la continuación

#### Scenario: La continuación no tiene turnos
- **GIVEN** una sesión local pasada a segundo plano con `/background`, sin ningún turno en la continuación
- **WHEN** el usuario la retoma y acepta detener la sesión en segundo plano
- **THEN** la sesión en segundo plano se detiene y se abre una terminal con la conversación anterior

#### Scenario: Primer turno mientras la pregunta está abierta
- **GIVEN** la pregunta para detener una continuación que no tenía turnos al empezar a retomar
- **WHEN** la continuación completa su primer turno y después el usuario responde que sí
- **THEN** se abre una terminal con la continuación, incluido ese turno

#### Scenario: El usuario siguió en la conversación anterior
- **GIVEN** una sesión local MUERTA cuya conversación tiene turnos posteriores a su paso a segundo plano
- **WHEN** el usuario la retoma
- **THEN** se retoma esa conversación y no la continuación

#### Scenario: El usuario rechaza detener la continuación
- **GIVEN** una sesión local MUERTA cuya continuación sigue en segundo plano
- **WHEN** el usuario la retoma y responde que no
- **THEN** no se lanza Claude Code, la continuación sigue en marcha y la sesión sigue MUERTA
- **AND** si la vuelve a retomar, el sistema pregunta otra vez

#### Scenario: Transcript ilegible
- **GIVEN** una sesión local MUERTA cuyo transcript no existe o no se puede leer
- **WHEN** el usuario la retoma
- **THEN** se retoma la conversación guardada, sin error por esa causa

### Requirement: Opción para detener la conversación activa al retomar
El usuario SHALL poder elegir con la opción personalizable `claude-manager-resume-stop-running` qué ocurre al retomar una sesión MUERTA cuya conversación sigue en marcha: `ask` pregunta antes de detenerla, `t` la detiene sin preguntar y `nil` no la detiene nunca. El valor por defecto MUST ser `ask`.

#### Scenario: Valor por defecto
- **GIVEN** que el usuario no ha cambiado la opción `claude-manager-resume-stop-running`
- **WHEN** retoma una sesión MUERTA cuya conversación sigue en una sesión en segundo plano
- **THEN** el sistema pregunta antes de detenerla

#### Scenario: Cambiar la opción con customize
- **WHEN** el usuario abre `customize-option` sobre `claude-manager-resume-stop-running`
- **THEN** puede elegir entre preguntar, detener sin preguntar y no detener nunca, dentro del grupo `claude-manager`
