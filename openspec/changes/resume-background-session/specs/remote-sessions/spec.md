# Spec Delta

## ADDED Requirements

### Requirement: Retomar una sesión remota que sigue en segundo plano
Si en el host remoto la conversación de una sesión MUERTA está en una sesión en segundo plano de Claude Code, el sistema MUST NOT lanzar Claude Code sobre ella sin antes detenerla, y SHALL ofrecer al usuario detenerla y retomarla aquí. La comprobación no abre conexiones ssh adicionales cuando no hay sesión en segundo plano.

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
