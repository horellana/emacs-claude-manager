# Spec Delta

## ADDED Requirements

### Requirement: Los agentes de la vista de agentes no afectan a la fila
Los eventos de un agente lanzado desde la vista de agentes de Claude Code, abierta en la terminal de una sesión, MUST NOT cambiar el estado, el título ni la conversación guardada de esa sesión, sea local o remota. La sesión SHALL seguir actualizando su fila cuando el usuario vuelve a ella. Si no se puede saber si un evento viene de uno de esos agentes, SHALL aplicarse.

#### Scenario: Lanzar un agente desde la vista
- **GIVEN** una sesión viva cuyo usuario abrió la vista de agentes con `←`
- **WHEN** el usuario lanza ahí un agente nuevo, y el agente trabaja y termina
- **THEN** sus eventos no cambian el estado de la fila ni su conversación guardada

#### Scenario: Volver a la sesión tras lanzar un agente
- **GIVEN** una sesión desde cuya vista de agentes se lanzó un agente
- **WHEN** el usuario vuelve a la sesión, envía un mensaje y Claude Code termina de responder
- **THEN** la fila pasa por TRABAJANDO y termina en TERMINÓ o ESPERA
- **AND** la conversación guardada es la de la sesión y no la del agente

#### Scenario: Retomar tras lanzar un agente
- **GIVEN** una sesión desde cuya vista de agentes se lanzó un agente y que después murió
- **WHEN** el usuario la retoma
- **THEN** se abre la conversación de la sesión y no la del agente

#### Scenario: Solo una de las señales indica un agente
- **GIVEN** una sesión en segundo plano cuyos datos la señalan como agente en un campo pero no en el otro
- **WHEN** Claude Code emite un evento
- **THEN** el evento llega al panel
