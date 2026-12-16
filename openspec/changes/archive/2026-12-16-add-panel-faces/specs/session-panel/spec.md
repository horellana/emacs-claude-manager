## ADDED Requirements

### Requirement: Color del estado según la atención que pide
La celda de estado SHALL mostrarse con un face propio por estado: PERMISO como error en negrita, TERMINÓ como éxito en negrita, TRABAJANDO sin color, ESPERA y MUERTA atenuadas, y MUERTA (conexión) como advertencia. En las filas PERMISO y TERMINÓ el nombre MUST ir en negrita.

#### Scenario: Sesión que pide permiso
- **GIVEN** una sesión en PERMISO
- **WHEN** el usuario mira el panel
- **THEN** la celda de estado usa el face de PERMISO, que hereda de `error`
- **AND** el nombre de la fila va en negrita

#### Scenario: Sesión que terminó
- **GIVEN** una sesión en TERMINÓ
- **WHEN** el usuario mira el panel
- **THEN** la celda de estado usa el face de TERMINÓ, que hereda de `success`
- **AND** el nombre de la fila va en negrita

#### Scenario: Sesión trabajando o en espera
- **GIVEN** una sesión en TRABAJANDO y otra en ESPERA
- **WHEN** el usuario mira el panel
- **THEN** el estado TRABAJANDO no tiene color propio y el estado ESPERA va atenuado
- **AND** el nombre de ninguna de las dos va en negrita

#### Scenario: Sesión muerta por pérdida de conexión
- **GIVEN** una sesión remota MUERTA porque se perdió la conexión
- **WHEN** el usuario mira el panel
- **THEN** la celda `MUERTA (conexión)` usa el face de advertencia

### Requirement: Filas de sesiones muertas atenuadas
Todas las celdas de una sesión MUERTA SHALL ir atenuadas, incluida la de estado, salvo la celda de estado de una MUERTA (conexión), que conserva su advertencia.

#### Scenario: Sesión muerta
- **GIVEN** una sesión MUERTA con tags, contexto y host remoto
- **WHEN** el usuario mira el panel
- **THEN** todas las celdas de su fila van atenuadas

#### Scenario: Sesión muerta por conexión
- **GIVEN** una sesión MUERTA por pérdida de conexión
- **WHEN** el usuario mira el panel
- **THEN** la celda de estado va como advertencia y el resto de la fila va atenuada

### Requirement: Columnas secundarias diferenciadas
En sesiones no muertas, las columnas secundarias SHALL mostrarse así: Tags y Herr. con faces propios; Tiempo y `local` atenuados; un host remoto con un face propio; la marca `*` de WT en negrita; `—`, `…` y celdas vacías atenuadas; `?` de WT y de Host como advertencia. En PERMISO, la herramienta MUST mostrarse como error.

#### Scenario: Host local y remoto
- **GIVEN** una sesión local y otra en el host `build`
- **WHEN** el usuario mira el panel
- **THEN** `local` va atenuado y `build` usa el face de host remoto

#### Scenario: Herramienta que pide permiso
- **GIVEN** una sesión en PERMISO cuya herramienta en curso es `Bash`
- **WHEN** el usuario mira el panel
- **THEN** la celda `Bash` usa el face de error

#### Scenario: Cálculo de worktrees fallido
- **GIVEN** una sesión cuyo cálculo de worktrees falló y muestra `2 625M?`
- **WHEN** el usuario mira el panel
- **THEN** la marca `?` usa el face de advertencia y el valor `2 625M` no lleva color propio

#### Scenario: Sesión dentro de un worktree
- **GIVEN** una sesión cuya celda WT es `2 625M*`
- **WHEN** el usuario mira el panel
- **THEN** la marca `*` va en negrita

#### Scenario: Contexto sin dato
- **GIVEN** una sesión sin turnos terminados
- **WHEN** el usuario mira el panel
- **THEN** la celda de contexto `—` va atenuada

### Requirement: Umbrales de contexto usado
La celda de contexto SHALL ir como advertencia desde un umbral bajo y como error desde un umbral alto, ambos configurables por el usuario y por defecto 70 % y 90 %. Por debajo del umbral bajo MUST ir sin color propio.

#### Scenario: Contexto bajo
- **GIVEN** una sesión con contexto `45%`
- **WHEN** el usuario mira el panel
- **THEN** la celda de contexto no tiene color propio

#### Scenario: Contexto en el umbral bajo
- **GIVEN** los umbrales por defecto y una sesión con contexto `70%`
- **WHEN** el usuario mira el panel
- **THEN** la celda de contexto usa el face de advertencia

#### Scenario: Contexto en el umbral alto
- **GIVEN** los umbrales por defecto y una sesión con contexto `90%`
- **WHEN** el usuario mira el panel
- **THEN** la celda de contexto usa el face de error

#### Scenario: Umbrales personalizados
- **GIVEN** el usuario configuró los umbrales en 50 % y 80 %
- **WHEN** una sesión tiene contexto `60%`
- **THEN** la celda de contexto usa el face de advertencia

### Requirement: Espera prolongada
Cuando una sesión lleva en PERMISO o TERMINÓ al menos un tiempo configurable (por defecto 5 minutos), la celda de tiempo SHALL ir como advertencia en vez de atenuada. En los demás estados MUST seguir atenuada.

#### Scenario: Permiso sin atender
- **GIVEN** una sesión que pasó a PERMISO hace 6 minutos
- **WHEN** el usuario mira el panel
- **THEN** la celda de tiempo usa el face de advertencia

#### Scenario: Permiso reciente
- **GIVEN** una sesión que pasó a PERMISO hace 30 segundos
- **WHEN** el usuario mira el panel
- **THEN** la celda de tiempo va atenuada

#### Scenario: Trabajando mucho rato
- **GIVEN** una sesión en TRABAJANDO desde hace 20 minutos
- **WHEN** el usuario mira el panel
- **THEN** la celda de tiempo va atenuada

### Requirement: Colores personalizables que siguen el tema
Cada face del panel SHALL pertenecer al grupo de personalización `claude-manager-faces` y MUST heredar de faces estándar de Emacs sin fijar colores propios, para adaptarse al tema activo. El usuario MUST poder cambiar cualquiera con las herramientas nativas de personalización de faces.

#### Scenario: Faces sin colores fijos
- **WHEN** se inspecciona cualquier face del grupo `claude-manager-faces`
- **THEN** define una herencia y no define color de primer plano ni de fondo

#### Scenario: Personalización por el usuario
- **GIVEN** el usuario cambió el color del face de PERMISO
- **WHEN** el panel se refresca
- **THEN** las celdas PERMISO se ven con el color elegido por el usuario

#### Scenario: Cambio de tema
- **GIVEN** el panel abierto con un tema claro
- **WHEN** el usuario carga un tema oscuro
- **THEN** los colores del panel siguen los faces estándar del tema nuevo sin reiniciar el panel

### Requirement: El color no es la única señal
Agregar colores MUST NOT cambiar el texto de ninguna celda: el estado, los valores y las marcas `*` y `?` se siguen leyendo sin color, por ejemplo en una terminal sin colores.

#### Scenario: Texto intacto
- **GIVEN** una sesión en PERMISO con contexto `92%`
- **WHEN** se lee el texto de su fila sin propiedades
- **THEN** es idéntico al que mostraba el panel antes de agregar colores

### Requirement: Tooltips explicativos
Las celdas de estado, contexto y worktrees SHALL mostrar al pasar el puntero un texto que explica su valor, como "62 % del contexto usado" o "2 worktrees, 625M; la sesión está dentro de uno".

#### Scenario: Tooltip de contexto
- **GIVEN** una sesión con contexto `62%`
- **WHEN** el usuario pasa el puntero sobre la celda
- **THEN** ve un texto que explica que es el porcentaje del contexto usado en el último turno

#### Scenario: Tooltip de worktrees con fallo
- **GIVEN** una sesión cuya celda WT termina en `?`
- **WHEN** el usuario pasa el puntero sobre la celda
- **THEN** ve un texto que explica que el último cálculo falló y que el valor es el último conocido
