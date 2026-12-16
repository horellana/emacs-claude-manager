## MODIFIED Requirements

### Requirement: Contenido de cada fila
Cada fila del panel SHALL mostrar el estado, el nombre, los tags, el tiempo transcurrido desde el último cambio de estado de la sesión, la herramienta en curso, los subagentes activos, el contexto usado, los worktrees del repo y el host.

#### Scenario: Fila de una sesión activa
- **GIVEN** una sesión local llamada "Fix parser" con tag `aoc-2026` que pasó a TRABAJANDO hace 10 segundos
- **WHEN** el usuario mira el panel
- **THEN** su fila muestra el estado TRABAJANDO, el nombre "Fix parser", el tag `aoc-2026`, un tiempo de unos 10 segundos y el host `local`

#### Scenario: Columna de worktrees en el encabezado
- **WHEN** el usuario abre el panel
- **THEN** el encabezado incluye la columna `WT`

## ADDED Requirements

### Requirement: Worktrees del repo
La fila de una sesión viva SHALL mostrar cuántos worktrees de Claude Code tiene el repo git de su directorio y el disco que ocupan en total, como `<n> <tamaño>` (por ejemplo `3 1.2G`), con unidades de 1024. Solo cuentan los worktrees registrados en git bajo `<repo>/.claude/worktrees/` que no están marcados como prunable. Todas las sesiones de un mismo repo en el mismo host MUST mostrar el mismo valor.

#### Scenario: Repo con worktrees de Claude Code
- **GIVEN** una sesión en un repo con dos worktrees en `.claude/worktrees/` que ocupan 1 GiB y 200 MiB
- **WHEN** se calculan sus worktrees
- **THEN** la fila muestra `2 1.2G`

#### Scenario: Dos sesiones del mismo repo
- **GIVEN** dos sesiones vivas en el mismo repo y el mismo host, una en el directorio principal y otra dentro de uno de sus worktrees
- **WHEN** se calculan sus worktrees
- **THEN** las dos filas muestran el mismo número y el mismo tamaño

#### Scenario: Mismo directorio en hosts distintos
- **GIVEN** una sesión local y una remota cuyo repo tiene la misma ruta
- **WHEN** se calculan sus worktrees
- **THEN** cada fila muestra los worktrees de su propio host

#### Scenario: Worktrees fuera de .claude/worktrees
- **GIVEN** un repo con un worktree en `../feature-x` y ninguno en `.claude/worktrees/`
- **WHEN** se calculan sus worktrees
- **THEN** la columna `WT` de la sesión queda vacía

#### Scenario: Worktree borrado sin git
- **GIVEN** un repo cuyo único worktree en `.claude/worktrees/` se borró del disco sin `git worktree remove`
- **WHEN** se calculan sus worktrees
- **THEN** ese worktree no cuenta y la columna `WT` queda vacía

#### Scenario: Directorio fuera de un repo git
- **WHEN** se calculan los worktrees de una sesión cuyo directorio no está en un repo git
- **THEN** la columna `WT` queda vacía

#### Scenario: Sesión muerta
- **WHEN** una sesión pasa a MUERTA
- **THEN** su columna `WT` queda vacía y no se calcula

### Requirement: Sesión dentro de un worktree
Cuando el directorio de una sesión está dentro de uno de los worktrees contados de su repo, la columna `WT` de esa fila SHALL terminar con `*`. Las demás sesiones del repo MUST NOT llevar la marca.

#### Scenario: Sesión lanzada en un worktree
- **GIVEN** dos sesiones del mismo repo, una en `.claude/worktrees/fix-a` y otra en el directorio principal
- **WHEN** el repo tiene 3 worktrees que ocupan 1.2 GiB
- **THEN** la primera muestra `3 1.2G*` y la segunda `3 1.2G`

### Requirement: Recálculo de worktrees
El sistema SHALL recalcular los worktrees de un repo cuando una de sus sesiones termina un turno, cuando termina uno de sus subagentes o cuando la sesión termina, y SHALL calcularlo como máximo una vez cada 60 segundos por repo y host. El comando de refresco del panel SHALL recalcular los repos de todas las sesiones vivas sin esperar ese intervalo. Nunca SHALL haber dos cálculos simultáneos del mismo repo.

#### Scenario: Primer cálculo
- **GIVEN** una sesión recién creada sin valor de worktrees
- **WHEN** Claude Code termina su primer turno
- **THEN** la columna `WT` muestra `…` mientras se calcula y después el resultado

#### Scenario: Eventos seguidos
- **GIVEN** un repo cuyo último cálculo terminó hace 10 segundos
- **WHEN** Claude Code termina otro turno en una sesión de ese repo
- **THEN** el repo no se recalcula hasta que pasen los 60 segundos, y entonces se recalcula una sola vez

#### Scenario: Evento durante un cálculo
- **GIVEN** un cálculo de un repo en curso
- **WHEN** termina un subagente de una sesión de ese repo
- **THEN** no se inicia un segundo cálculo simultáneo y el repo queda pendiente de recálculo

#### Scenario: Refresco manual
- **GIVEN** un repo calculado hace 5 segundos
- **WHEN** el usuario pulsa `g` en el panel
- **THEN** el repo se recalcula sin esperar el intervalo de 60 segundos

#### Scenario: Sin eventos
- **GIVEN** un panel visible y sesiones en ESPERA sin eventos nuevos
- **WHEN** pasan varios minutos
- **THEN** no se ejecuta ningún cálculo de worktrees

### Requirement: Fallo del cálculo de worktrees
El cálculo de worktrees es de mejor esfuerzo. Si no termina en 30 segundos SHALL cancelarse, y si falla o se cancela, la fila SHALL mostrar el último valor conocido seguido de `?`, o solo `?` si no hay ninguno. El repo MUST NOT recalcularse hasta el siguiente evento que lo dispare. El panel MUST seguir funcionando en todos los casos.

#### Scenario: Cálculo que excede el tiempo
- **GIVEN** un repo cuya fila muestra `2 340M` y cuyo cálculo de tamaño tarda más de 30 segundos
- **WHEN** se recalcula
- **THEN** el cálculo se cancela a los 30 segundos y la fila muestra `2 340M?`

#### Scenario: Falta git en la máquina
- **GIVEN** una sesión en una máquina sin `git`
- **WHEN** se calculan sus worktrees
- **THEN** la columna `WT` muestra `?` y el resto del panel funciona con normalidad

#### Scenario: Cálculo correcto tras un fallo
- **GIVEN** un repo cuya fila muestra `2 340M?`
- **WHEN** el siguiente cálculo termina bien
- **THEN** la fila muestra el nuevo valor sin `?`

#### Scenario: Cálculo largo sin bloquear
- **GIVEN** un repo cuyos worktrees tardan 20 segundos en medirse
- **WHEN** se recalcula
- **THEN** el usuario puede seguir editando en otro buffer sin pausas perceptibles
