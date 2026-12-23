# Spec Delta

## ADDED Requirements

### Requirement: Velocidad de la rueda
El usuario SHALL poder elegir cuántas líneas avanza Claude Code por cada muesca de la rueda en las sesiones a pantalla completa, locales y remotas. Por defecto SHALL ser 3. El valor SHALL aplicarse al crear o retomar una sesión, sin modificar la configuración global de Claude Code. Un valor que no sea un entero positivo SHALL tratarse como no fijar ninguna velocidad.

#### Scenario: Valor por defecto
- **GIVEN** un usuario que no ha configurado la velocidad de la rueda
- **WHEN** crea una sesión y gira la rueda una muesca sobre una conversación más larga que la ventana
- **THEN** la conversación avanza 3 líneas

#### Scenario: Valor elegido por el usuario
- **GIVEN** la velocidad de la rueda configurada en 5
- **WHEN** el usuario crea una sesión
- **THEN** Claude Code recibe la velocidad 5 para esa sesión

#### Scenario: Sesión remota
- **GIVEN** la velocidad de la rueda configurada en 5
- **WHEN** el usuario crea una sesión en `/ssh:mac:/Users/hector/proyecto`
- **THEN** el proceso de Claude Code en `mac` recibe la velocidad 5
- **AND** la configuración global de Claude Code en `mac` no cambia

#### Scenario: Retomar una sesión
- **GIVEN** una sesión MUERTA creada con la velocidad 3
- **WHEN** el usuario cambia la velocidad a 5 y retoma la sesión
- **THEN** Claude Code recibe la velocidad 5

#### Scenario: Sin velocidad fijada
- **GIVEN** la velocidad de la rueda configurada en `nil`
- **WHEN** el usuario crea una sesión
- **THEN** claude-manager no pasa ninguna velocidad a Claude Code
- **AND** vale la que el usuario tenga en su configuración de Claude Code, si la tiene

#### Scenario: Valor no válido
- **GIVEN** la velocidad de la rueda configurada en `0`, `-1`, `1.5` o `"3"`
- **WHEN** el usuario crea una sesión
- **THEN** la sesión se lanza sin que claude-manager pase ninguna velocidad
