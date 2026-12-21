## MODIFIED Requirements

### Requirement: Nombre automático con prioridad del nombre manual
El nombre de una sesión SHALL ser, en orden de prioridad: el nombre que le dio el usuario; si no hay, el título que Claude Code generó para la conversación; si no hay, el nombre del directorio de lanzamiento. El título generado SHALL tomarse del título de terminal que Claude Code emite, sin su marca de estado inicial, en cuanto llega y mientras la sesión esté viva, local o remota; el título del transcript SHALL usarse como respaldo. Un título vacío MUST NOT reemplazar al anterior.

#### Scenario: Sesión nueva sin título todavía
- **WHEN** se crea una sesión en `~/Projects/cv-maker`
- **THEN** su nombre es `cv-maker`

#### Scenario: Claude genera un título
- **GIVEN** una sesión sin nombre manual
- **WHEN** Claude Code genera un título para la conversación
- **THEN** el nombre de la sesión pasa a ser ese título

#### Scenario: El título llega por la terminal antes del fin del turno
- **GIVEN** una sesión viva sin nombre manual, en TRABAJANDO
- **WHEN** Claude Code emite el título de terminal "◑ Lentitud del CI en synapse"
- **THEN** el nombre de la sesión pasa a ser "Lentitud del CI en synapse" sin esperar a que termine el turno

#### Scenario: Sesión remota
- **GIVEN** una sesión viva sin nombre manual en `/ssh:mac:/Users/hector/work/synapse-platform`
- **WHEN** Claude Code emite el título de terminal "✳ Lentitud del CI en synapse"
- **THEN** el nombre de la sesión pasa a ser "Lentitud del CI en synapse"

#### Scenario: Solo cambia la marca de estado
- **GIVEN** una sesión cuyo nombre es "Lentitud del CI en synapse"
- **WHEN** Claude Code emite "◐ Lentitud del CI en synapse" y luego "✳ Lentitud del CI en synapse"
- **THEN** el nombre de la sesión no cambia y el registro guardado no se vuelve a escribir

#### Scenario: Título de terminal vacío
- **GIVEN** una sesión cuyo nombre es "Fix parser"
- **WHEN** Claude Code emite un título de terminal vacío o formado solo por la marca de estado
- **THEN** el nombre de la sesión sigue siendo "Fix parser"

#### Scenario: El usuario renombra la sesión
- **WHEN** el usuario renombra una sesión a "diseño-estados"
- **THEN** su nombre es "diseño-estados"
- **AND** sigue siéndolo aunque Claude Code genere o cambie su título

#### Scenario: El usuario borra el nombre manual
- **GIVEN** una sesión renombrada a "diseño-estados" cuyo título generado es "Fix parser"
- **WHEN** el usuario la renombra con un texto vacío
- **THEN** su nombre vuelve a ser "Fix parser"

#### Scenario: Título generado mientras había nombre manual
- **GIVEN** una sesión viva renombrada a "diseño-estados" y sin título generado
- **WHEN** Claude Code emite el título de terminal "✳ Fix parser" y después el usuario la renombra con un texto vacío
- **THEN** su nombre pasa a ser "Fix parser"

#### Scenario: El título automático no está disponible
- **GIVEN** una sesión sin nombre manual
- **WHEN** el título de Claude Code no se puede obtener
- **THEN** la sesión conserva el nombre del directorio y el panel sigue funcionando
