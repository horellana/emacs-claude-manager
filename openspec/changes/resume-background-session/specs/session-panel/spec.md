# Spec Delta

## ADDED Requirements

### Requirement: Retomar una sesión que sigue en segundo plano
Si la conversación de una sesión local MUERTA está en una sesión en segundo plano de Claude Code en esta máquina, el sistema MUST NOT lanzar Claude Code sobre ella sin antes detenerla, y SHALL ofrecer al usuario detenerla y retomarla aquí.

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

#### Scenario: No se detiene a tiempo
- **GIVEN** una sesión local MUERTA cuya conversación está en una sesión en segundo plano que no se detiene en 10 segundos
- **WHEN** el usuario la retoma y acepta detenerla
- **THEN** el sistema muestra un mensaje que dice que no pudo detenerla
- **AND** no se lanza Claude Code y la sesión sigue MUERTA

#### Scenario: Sin sesión en segundo plano de esa conversación
- **GIVEN** una sesión local MUERTA y ninguna sesión en segundo plano de su conversación, o un `claude` que no informa de ellas
- **WHEN** el usuario la retoma
- **THEN** no se pregunta nada y la sesión se retoma como siempre
