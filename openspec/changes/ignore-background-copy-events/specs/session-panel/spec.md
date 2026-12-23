# Spec Delta

## ADDED Requirements

### Requirement: Las bifurcaciones no afectan a la fila
Los eventos de una bifurcación en segundo plano, como la que crea `/fork`, MUST NOT cambiar el estado, el título ni la conversación guardada de la sesión de la que salió, sea local o remota. Los cambios de conversación dentro de la terminal de la sesión SHALL seguir actualizando la fila, también cuando Claude Code ejecuta esa conversación en segundo plano. Si no se puede saber si un evento viene de una bifurcación, SHALL aplicarse.

#### Scenario: Bifurcar y seguir en la original
- **GIVEN** una sesión viva en ESPERA cuyo usuario ejecuta `/fork` con un mensaje
- **WHEN** la bifurcación trabaja y termina en segundo plano
- **THEN** la fila conserva su estado y su título

#### Scenario: Retomar tras bifurcar
- **GIVEN** una sesión cuyo usuario ejecutó `/fork` y que después murió sin más mensajes
- **WHEN** el usuario la retoma
- **THEN** se abre la conversación original y no la bifurcación

#### Scenario: Volver de la vista de agentes
- **GIVEN** una sesión viva cuyo usuario abrió la vista de agentes con `←`, lo que la pasa a segundo plano, y volvió a ella en la misma terminal
- **WHEN** el usuario envía un mensaje y Claude Code termina de responder
- **THEN** la fila pasa por TRABAJANDO y termina en TERMINÓ o ESPERA
- **AND** la conversación guardada es la que está en la terminal

#### Scenario: Pasar a segundo plano con un mensaje
- **GIVEN** una sesión que el usuario pasó a segundo plano con `/background` y un mensaje
- **WHEN** la copia trabaja y termina
- **THEN** la fila sigue en MUERTA
- **AND** al retomarla, el sistema encuentra la copia y ofrece detenerla si sigue en segundo plano

#### Scenario: Limpiar la conversación
- **GIVEN** una sesión viva
- **WHEN** el usuario ejecuta `/clear` y envía un mensaje
- **THEN** la conversación guardada pasa a ser la nueva

#### Scenario: Datos de la sesión en segundo plano ilegibles
- **GIVEN** una sesión en segundo plano cuyo `state.json` no existe o no se puede leer
- **WHEN** Claude Code emite un evento
- **THEN** el evento llega al panel

#### Scenario: Emacs abierto desde una bifurcación
- **GIVEN** un Emacs cuyo entorno tiene la variable `CLAUDE_JOB_DIR` de una bifurcación
- **WHEN** el usuario crea una sesión local y Claude Code termina de responder
- **THEN** los eventos de la sesión llegan al panel
