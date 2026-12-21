# Spec Delta

## MODIFIED Requirements

### Requirement: Eventos de sesiones remotas
Los eventos de hooks de una sesión remota SHALL llegar al Emacs local y producir los mismos estados y tiempos que en una sesión local. El canal de vuelta MUST ser accesible solo para el usuario en el host remoto y MUST existir solo mientras dura la sesión. Lo que el canal expone en el host MUST ser el canal de eventos propio del sistema, nunca el servidor de Emacs.

#### Scenario: Claude termina su turno en el remoto
- **GIVEN** una sesión remota en TRABAJANDO
- **WHEN** Claude Code termina de responder en el host remoto
- **THEN** en a lo sumo 1 segundo la sesión pasa a TERMINÓ en el panel local

#### Scenario: Claude pide permiso en el remoto
- **GIVEN** una sesión remota en TRABAJANDO
- **WHEN** Claude Code pide permiso para una herramienta
- **THEN** la sesión pasa a NECESITA-PERMISO y aparece primera en el panel

#### Scenario: Otro usuario del remoto
- **GIVEN** una sesión remota viva
- **WHEN** otro usuario del host remoto intenta conectarse al canal de eventos de esa sesión
- **THEN** el sistema operativo remoto le niega el acceso

#### Scenario: Dos sesiones en el mismo host
- **GIVEN** dos sesiones remotas vivas en el mismo host y el mismo directorio
- **WHEN** cada una genera eventos
- **THEN** cada evento cambia solo el estado de su propia sesión

#### Scenario: Canal de una ejecución anterior
- **GIVEN** una sesión remota cuya conexión anterior se cortó dejando restos de su canal en el remoto
- **WHEN** el usuario la retoma
- **THEN** la sesión se lanza y sus eventos llegan al panel

#### Scenario: Un proceso del host intenta ejecutar código en Emacs
- **GIVEN** una sesión remota viva
- **WHEN** un proceso del mismo usuario en el host envía Lisp o un mensaje del protocolo de `server.el` por el canal reenviado
- **THEN** el Emacs local no evalúa nada y la conexión se cierra
