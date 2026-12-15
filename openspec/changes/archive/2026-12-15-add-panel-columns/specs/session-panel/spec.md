# Spec Delta

## MODIFIED Requirements

### Requirement: Contenido de cada fila
Cada fila del panel SHALL mostrar el estado, el nombre, los tags, el tiempo transcurrido desde el último cambio de estado de la sesión, la herramienta en curso, los subagentes activos, el contexto usado y el host.

#### Scenario: Fila de una sesión activa
- **GIVEN** una sesión local llamada "Fix parser" con tag `aoc-2026` que pasó a TRABAJANDO hace 10 segundos
- **WHEN** el usuario mira el panel
- **THEN** su fila muestra el estado TRABAJANDO, el nombre "Fix parser", el tag `aoc-2026`, un tiempo de unos 10 segundos y el host `local`

## ADDED Requirements

### Requirement: Herramienta en curso
La fila SHALL mostrar el nombre de la última herramienta que Claude Code empezó a usar en el turno en curso, mientras la sesión esté en TRABAJANDO o NECESITA-PERMISO. En cualquier otro estado la columna MUST quedar vacía.

#### Scenario: Claude empieza a usar una herramienta
- **GIVEN** una sesión en TRABAJANDO
- **WHEN** Claude Code empieza a usar la herramienta `Bash`
- **THEN** en a lo sumo 1 segundo la fila muestra `Bash`

#### Scenario: Claude pide permiso para una herramienta
- **GIVEN** una sesión que empezó a usar la herramienta `Edit`
- **WHEN** Claude Code pide permiso para continuar
- **THEN** la sesión está en NECESITA-PERMISO y la fila sigue mostrando `Edit`

#### Scenario: Cambia de herramienta
- **GIVEN** una sesión cuya fila muestra `Read`
- **WHEN** Claude Code empieza a usar la herramienta `Grep`
- **THEN** la fila muestra `Grep`

#### Scenario: El turno termina
- **GIVEN** una sesión cuya fila muestra `Bash`
- **WHEN** Claude Code termina su turno, el usuario lo interrumpe o el proceso termina
- **THEN** la columna de herramienta queda vacía

#### Scenario: Turno sin herramientas
- **WHEN** el usuario envía un prompt y Claude Code responde sin usar herramientas
- **THEN** la columna de herramienta queda vacía durante todo el turno

### Requirement: Subagentes activos
La fila SHALL mostrar cuántos subagentes de la sesión empezaron y aún no terminaron. Con cero subagentes activos la columna MUST quedar vacía. El conteo MUST volver a cero cuando el proceso de la sesión termina, y nunca puede ser negativo.

#### Scenario: Claude lanza dos subagentes
- **GIVEN** una sesión sin subagentes activos
- **WHEN** Claude Code lanza dos subagentes
- **THEN** la fila muestra 2

#### Scenario: Un subagente termina
- **GIVEN** una sesión con 2 subagentes activos
- **WHEN** uno de ellos termina
- **THEN** la fila muestra 1

#### Scenario: Subagentes que siguen tras el fin del turno
- **GIVEN** una sesión con 1 subagente activo en segundo plano
- **WHEN** Claude Code termina su turno y el subagente sigue corriendo
- **THEN** la fila sigue mostrando 1

#### Scenario: Fin de un subagente que no se vio empezar
- **GIVEN** una sesión sin subagentes activos
- **WHEN** llega el fin de un subagente cuyo inicio no se registró
- **THEN** la columna sigue vacía

#### Scenario: El proceso termina con subagentes activos
- **GIVEN** una sesión con 1 subagente activo
- **WHEN** el proceso de Claude Code termina
- **THEN** la sesión pasa a MUERTA y la columna de subagentes queda vacía

### Requirement: Contexto usado
Cuando Claude Code termina un turno, la fila SHALL mostrar qué porcentaje de la ventana de contexto del modelo ocupó ese turno, redondeado a un número entero. El valor se obtiene como mejor esfuerzo: si no se puede obtener, la fila MUST mostrar el último valor conocido o, si no hay ninguno, `—`. El panel MUST seguir funcionando en todos los casos.

#### Scenario: Claude termina un turno
- **GIVEN** una sesión cuyo modelo tiene una ventana de 200 000 tokens
- **WHEN** Claude Code termina un turno que ocupó 50 000 tokens de contexto
- **THEN** la fila muestra `25%`

#### Scenario: Sesión renombrada a mano
- **GIVEN** una sesión con nombre manual
- **WHEN** Claude Code termina un turno
- **THEN** la columna de contexto se actualiza igual que en una sesión sin nombre manual

#### Scenario: Entradas grandes después de la respuesta
- **GIVEN** una sesión, local o remota, cuyo transcript tiene más de 64 KiB de adjuntos escritos después de la última respuesta del asistente
- **WHEN** Claude Code termina el turno
- **THEN** la columna de contexto muestra el porcentaje de esa respuesta

#### Scenario: Sesión sin turnos terminados
- **WHEN** se crea una sesión y aún no termina ningún turno
- **THEN** la columna de contexto muestra `—`

#### Scenario: El dato no se puede leer
- **GIVEN** una sesión cuya fila muestra `40%`
- **WHEN** Claude Code termina un turno y el uso de contexto no se puede obtener
- **THEN** la fila sigue mostrando `40%`

#### Scenario: Sesión remota
- **GIVEN** una sesión remota
- **WHEN** Claude Code termina un turno
- **THEN** la columna de contexto se actualiza sin bloquear Emacs

#### Scenario: Tras reiniciar Emacs
- **WHEN** el usuario reinicia Emacs y abre el panel
- **THEN** la columna de contexto de cada sesión muestra `—`

### Requirement: Host de la sesión
La fila SHALL mostrar `local` para las sesiones lanzadas en la máquina de Emacs y el nombre del host SSH para las sesiones remotas, también cuando la sesión está MUERTA.

#### Scenario: Sesión local
- **WHEN** el usuario crea una sesión en un directorio local
- **THEN** su fila muestra el host `local`

#### Scenario: Sesión remota
- **WHEN** el usuario crea una sesión en `/ssh:dev@build-box:~/proj`
- **THEN** su fila muestra el host `build-box`

#### Scenario: Sesión remota muerta tras reiniciar
- **GIVEN** una sesión remota en `build-box`
- **WHEN** el usuario reinicia Emacs y abre el panel
- **THEN** la sesión aparece MUERTA con el host `build-box`
