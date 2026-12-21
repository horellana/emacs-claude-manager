## MODIFIED Requirements

### Requirement: Nombre del buffer de una sesión
El nombre del buffer de una sesión SHALL empezar por `*claude-manager:<lugar>*`, donde `<lugar>` es el nombre del directorio de la sesión, precedido de `<host>:` si es remota. Si ya existe un buffer con ese nombre, el sistema SHALL distinguir el nuevo con un sufijo, sin preguntar al usuario. El nombre MUST NOT depender del directorio actual de Emacs, y MUST NOT ser uno que claude-code.el reconozca como buffer propio.

#### Scenario: Sesión local
- **WHEN** el usuario crea una sesión en `~/work/cv-maker`
- **THEN** su buffer se llama `*claude-manager:cv-maker*`

#### Scenario: Sesión remota
- **WHEN** el usuario crea una sesión en `/ssh:mac:/Users/hector/work/synapse-platform`
- **THEN** su buffer se llama `*claude-manager:mac:synapse-platform*`

#### Scenario: Dos sesiones en el mismo directorio
- **GIVEN** una sesión viva en `~/work/cv-maker`
- **WHEN** el usuario crea otra sesión en el mismo directorio
- **THEN** el buffer nuevo tiene un nombre distinto que empieza por `*claude-manager:cv-maker`
- **AND** el sistema no le pide al usuario ningún nombre

## ADDED Requirements

### Requirement: El buffer sigue al nombre de la sesión
Cuando la sesión tiene un nombre manual o un título generado, su buffer SHALL llamarse `*claude-manager:<lugar>* <nombre>`, con el nombre de la sesión en una sola línea y recortado a un largo máximo, y SHALL renombrarse cada vez que ese nombre cambie, sin afectar al proceso de Claude Code. Sin nombre manual ni título, el buffer SHALL llamarse `*claude-manager:<lugar>*`.

#### Scenario: El buffer sigue al título generado
- **GIVEN** una sesión viva sin nombre manual en `/ssh:mac:/Users/hector/work/synapse-platform`
- **WHEN** Claude Code genera el título "Lentitud del CI en synapse"
- **THEN** su buffer se llama `*claude-manager:mac:synapse-platform* Lentitud del CI en synapse`
- **AND** el proceso de Claude Code sigue vivo y la terminal sigue funcionando

#### Scenario: El buffer sigue al nombre manual
- **GIVEN** una sesión viva en `~/work/cv-maker` con el título generado "Fix parser"
- **WHEN** el usuario la renombra a "diseño-estados"
- **THEN** su buffer se llama `*claude-manager:cv-maker* diseño-estados`
- **WHEN** el usuario la renombra con un texto vacío
- **THEN** su buffer se llama `*claude-manager:cv-maker* Fix parser`

#### Scenario: Dos sesiones con el mismo nombre
- **GIVEN** una sesión viva en `~/work/cv-maker` cuyo buffer es `*claude-manager:cv-maker* Fix parser`
- **WHEN** otra sesión en el mismo directorio recibe también el título "Fix parser"
- **THEN** los dos buffers tienen nombres distintos que empiezan por `*claude-manager:cv-maker* Fix parser`
- **AND** el sistema no le pide al usuario ningún nombre

#### Scenario: Nombre largo o con saltos de línea
- **GIVEN** una sesión viva en `~/work/cv-maker`
- **WHEN** su nombre tiene saltos de línea o supera el largo máximo
- **THEN** el nombre de su buffer ocupa una sola línea y no supera `*claude-manager:cv-maker* ` más el largo máximo

#### Scenario: El usuario renombró el buffer a mano
- **GIVEN** una sesión viva cuyo buffer el usuario renombró con `M-x rename-buffer`
- **WHEN** el nombre de la sesión cambia
- **THEN** el buffer pasa a llamarse según el nombre de la sesión, como cualquier otro
