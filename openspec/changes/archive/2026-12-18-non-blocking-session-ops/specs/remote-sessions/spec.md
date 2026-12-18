## MODIFIED Requirements

### Requirement: Emacs no se bloquea con sesiones remotas
Recibir eventos de sesiones remotas, leer su título, calcular sus worktrees, redibujar el panel, crear, retomar y terminar sesiones remotas y desbloquear el llavero MUST NOT hacer I/O síncrona con el host remoto. Toda llamada al host MUST tener un tiempo límite explícito y, al agotarse o cancelarse, MUST terminar sus procesos locales.

#### Scenario: Host lento durante la lectura del título
- **GIVEN** una sesión remota cuyo host tarda varios segundos en responder
- **WHEN** Claude Code termina un turno y se lee su título
- **THEN** el usuario puede seguir editando en otro buffer sin pausas perceptibles

#### Scenario: Host lento durante el cálculo de worktrees
- **GIVEN** una sesión remota cuyo host tarda varios segundos en responder
- **WHEN** se calculan los worktrees de su repo
- **THEN** el usuario puede seguir editando en otro buffer sin pausas perceptibles

#### Scenario: Host lento al retomar
- **GIVEN** una sesión remota MUERTA cuyo host tarda varios segundos en responder al preflight
- **WHEN** el usuario la retoma
- **THEN** el comando vuelve al instante y el usuario puede seguir editando en otro buffer sin pausas perceptibles hasta que la sesión se lanza o falla

#### Scenario: Host lento al crear
- **GIVEN** un host que tarda varios segundos en responder
- **WHEN** el usuario crea una sesión en ese host
- **THEN** el comando vuelve al instante y el usuario puede seguir editando en otro buffer sin pausas perceptibles

#### Scenario: Esperar a que termine una sesión recién matada
- **GIVEN** una sesión remota que el usuario acaba de terminar y cuyo proceso aún sigue vivo en el host
- **WHEN** el usuario la retoma dentro del periodo de gracia
- **THEN** el sistema vuelve a comprobar el host con timers hasta que el proceso termina o se agota el periodo, sin bloquear Emacs

#### Scenario: Cancelar una operación remota
- **GIVEN** una operación remota en curso con un ssh vivo
- **WHEN** el usuario la cancela
- **THEN** el ssh y sus procesos hijos locales terminan

## ADDED Requirements

### Requirement: Contraseña del llavero pedida al responder
Cuando una operación remota descubre que el llavero del host está bloqueado y no hay contraseña recordada, la operación SHALL pausarse en CONFIRMAR. La contraseña SHALL pedirse en el minibuffer con entrada oculta solo cuando el usuario responde sobre esa fila, y su verificación MUST NOT bloquear Emacs.

#### Scenario: Llavero bloqueado al retomar
- **GIVEN** una sesión remota MUERTA en un host macOS con el llavero bloqueado y sin contraseña recordada
- **WHEN** el usuario la retoma
- **THEN** la fila pasa a CONFIRMAR sin abrir el minibuffer
- **AND** al pulsar la tecla de retomar sobre la fila se pide la contraseña con entrada oculta y, si es correcta, la sesión se lanza

#### Scenario: Contraseña recordada
- **GIVEN** una contraseña del host recordada y vigente
- **WHEN** el usuario crea o retoma una sesión en ese host con el llavero bloqueado
- **THEN** la operación no se pausa y la sesión se lanza sin volver a pedirla
