# Spec Delta

## ADDED Requirements

### Requirement: Modo de dibujo de Claude Code fijado por sesión
Cada sesión que el sistema lanza o retoma, local o remota, SHALL arrancar Claude Code en el modo de dibujo configurado en el paquete, que por defecto es el de pantalla completa. El modo SHALL fijarse solo para esa sesión: el sistema MUST NOT modificar la configuración global de Claude Code en ninguna máquina. Si el usuario desactiva la opción, el sistema MUST NOT fijar el modo, y cada sesión SHALL usar el que indique la configuración de Claude Code de su máquina.

#### Scenario: Sesión remota en un host sin modo configurado
- **GIVEN** un host remoto cuya configuración global de Claude Code no fija el modo de dibujo
- **WHEN** el usuario lanza una sesión en ese host con la opción por defecto
- **THEN** Claude Code arranca en pantalla completa
- **AND** la configuración global de Claude Code del host no cambia

#### Scenario: Sesión local con la opción por defecto
- **WHEN** el usuario lanza o retoma una sesión local con la opción por defecto
- **THEN** Claude Code arranca en pantalla completa

#### Scenario: Opción desactivada
- **GIVEN** el usuario desactivó la opción del modo de dibujo
- **WHEN** lanza una sesión, local o remota
- **THEN** el sistema no fija el modo de dibujo
- **AND** la sesión sigue recibiendo los mismos hooks que antes

## MODIFIED Requirements

### Requirement: Historial completo de la terminal
La terminal de una sesión SHALL conservar todo lo que Claude Code ha escrito fuera de la pantalla alternativa desde que arrancó, sin descartar líneas antiguas, mientras el buffer exista. Cuando Claude Code dibuja en pantalla completa, la conversación se recorre con el scroll de Claude Code, y el sistema SHALL hacerle llegar ese scroll como en la terminal.

#### Scenario: Conversación larga
- **GIVEN** una sesión con la opción del modo de dibujo desactivada, en una máquina donde Claude Code dibuja en línea
- **AND** la salida de la sesión supera varias veces el alto de la ventana
- **WHEN** el usuario sube hasta el principio del buffer
- **THEN** ve la primera salida de Claude Code de esa sesión
