# Spec Delta

## ADDED Requirements

### Requirement: Las copias en segundo plano no afectan a la fila
Los eventos de una copia de la conversación que corre en segundo plano, como las que crean `/fork` y `/background`, MUST NOT cambiar el estado, el título ni la conversación guardada de la sesión de la que salió, sea local o remota. Los cambios de conversación dentro de la terminal de la sesión SHALL seguir actualizando la conversación guardada.

#### Scenario: Bifurcar y seguir en la original
- **GIVEN** una sesión viva en ESPERA cuyo usuario ejecuta `/fork` con un mensaje
- **WHEN** la bifurcación trabaja y termina en segundo plano
- **THEN** la fila conserva su estado y su título

#### Scenario: Retomar tras bifurcar
- **GIVEN** una sesión cuyo usuario ejecutó `/fork` y que después murió sin más mensajes
- **WHEN** el usuario la retoma
- **THEN** se abre la conversación original y no la bifurcación

#### Scenario: Pasar a segundo plano con un mensaje
- **GIVEN** una sesión que el usuario pasó a segundo plano con `/background` y un mensaje
- **WHEN** la copia trabaja y termina
- **THEN** la fila sigue en MUERTA
- **AND** al retomarla, el sistema encuentra la copia y ofrece detenerla si sigue en segundo plano

#### Scenario: Limpiar la conversación en primer plano
- **GIVEN** una sesión viva
- **WHEN** el usuario ejecuta `/clear` y envía un mensaje
- **THEN** la conversación guardada pasa a ser la nueva

#### Scenario: Emacs abierto desde una sesión en segundo plano
- **GIVEN** un Emacs cuyo entorno tiene la variable `CLAUDE_JOB_DIR`
- **WHEN** el usuario crea una sesión local y Claude Code termina de responder
- **THEN** los eventos de la sesión llegan al panel
