# Spec Delta

## ADDED Requirements

### Requirement: Sin trabajo de dibujo sobrante
La terminal de una sesión SHALL mostrar cada salida de Claude Code en cuanto Emacs la lee, y MUST NOT dejar programado trabajo posterior que vuelva a dibujar Emacs sin que haya salida nueva, tanto si el buffer de la sesión se ve como si no. El sistema MUST NOT cambiar el comportamiento de las terminales eat que no son sesiones de claude-manager.

#### Scenario: Salida que se dibuja al leerla
- **GIVEN** una sesión viva
- **WHEN** Emacs lee una salida de Claude Code
- **THEN** el buffer de la sesión ya contiene esa salida al terminar la lectura
- **AND** no queda pendiente ningún trabajo de dibujo para esa salida

#### Scenario: Sesión quieta tras una salida
- **GIVEN** una sesión viva que acaba de recibir una salida
- **WHEN** pasan varios segundos sin salida nueva
- **THEN** la terminal de la sesión no hace que Emacs se vuelva a dibujar

#### Scenario: Sesión que no se ve
- **GIVEN** una sesión viva cuyo buffer no se muestra en ninguna ventana
- **WHEN** Claude Code escribe una salida
- **THEN** el buffer queda actualizado y no queda pendiente ningún trabajo de dibujo

#### Scenario: Salida repartida en varias lecturas
- **GIVEN** una sesión viva
- **WHEN** una salida larga llega a Emacs en varios trozos
- **THEN** el contenido final del buffer es el mismo que si hubiera llegado entera

#### Scenario: Otras terminales del usuario
- **GIVEN** una terminal eat abierta por el usuario fuera de claude-manager
- **WHEN** hay sesiones de claude-manager vivas
- **THEN** esa terminal conserva los tiempos de dibujo configurados por el usuario
