# Spec Delta

## ADDED Requirements

### Requirement: Posición del cursor con solo la fila
Cuando Claude Code mueve el cursor indicando solo la fila, la terminal de la sesión SHALL llevarlo a la primera columna de esa fila, en sesiones locales y remotas y sin importar cómo llegue dividida la salida. El sistema MUST NOT cambiar el comportamiento de las terminales eat que no son sesiones de claude-manager.

#### Scenario: Programa que mueve el cursor indicando solo la fila
- **GIVEN** una sesión viva cuya terminal tiene al menos 50 filas
- **WHEN** Claude Code mueve el cursor a la fila 50 sin indicar la columna y escribe un texto
- **THEN** el texto aparece en la fila 50, desde la primera columna
- **AND** las demás filas no cambian

#### Scenario: Secuencia dividida entre dos lecturas
- **GIVEN** una sesión viva
- **WHEN** la orden de mover el cursor llega a Emacs partida en dos trozos
- **THEN** el texto aparece en la misma posición que si hubiera llegado entera

#### Scenario: Otras terminales del usuario
- **GIVEN** una terminal eat abierta por el usuario fuera de claude-manager
- **WHEN** hay sesiones de claude-manager vivas
- **THEN** esa terminal procesa su salida igual que sin claude-manager
