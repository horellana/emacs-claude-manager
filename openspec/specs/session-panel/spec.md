# session-panel Specification

## Purpose

Permite ver de un vistazo, desde Emacs, en qué estado está cada sesión de Claude Code lanzada desde Emacs, y operarlas (crear, abrir, renombrar, etiquetar, terminar y retomar) desde un único panel.

## Requirements

### Requirement: Lanzar sesiones transparentes desde Emacs
El sistema SHALL lanzar cada sesión ejecutando el CLI oficial `claude` sin modificar en una terminal dentro de Emacs, usando la autenticación que el usuario ya tiene configurada (incluida la suscripción). El sistema MUST NOT modificar la configuración global de Claude Code del usuario.

#### Scenario: Crear una sesión desde el panel
- **WHEN** el usuario crea una sesión desde el panel eligiendo un directorio
- **THEN** se abre un buffer de terminal con Claude Code ejecutándose en ese directorio
- **AND** la sesión aparece en el panel

#### Scenario: La configuración global queda intacta
- **GIVEN** el archivo de configuración global de Claude Code del usuario
- **WHEN** el usuario crea, usa y termina sesiones desde Emacs
- **THEN** ese archivo no cambia

#### Scenario: Sesiones fuera de Emacs no se ven afectadas
- **WHEN** el usuario ejecuta `claude` en una terminal fuera de Emacs mientras hay sesiones en el panel
- **THEN** esa sesión no aparece en el panel
- **AND** esa sesión no envía eventos a Emacs

### Requirement: Dependencias verificadas antes de lanzar
Antes de crear o retomar una sesión, el sistema SHALL comprobar que están disponibles todos los programas externos que necesita, incluido un `nc` que admita sockets Unix. Si falta alguno, MUST negarse con un error que nombre los que faltan, sin lanzar Claude Code ni registrar nada. El sistema MUST NOT necesitar `emacsclient` ni el servidor de Emacs.

#### Scenario: Falta un programa externo
- **GIVEN** que `jq` no está instalado
- **WHEN** el usuario crea una sesión
- **THEN** el sistema muestra un error que nombra `jq`
- **AND** no se lanza ningún proceso ni aparece ninguna fila nueva

#### Scenario: Retomar sin dependencias
- **GIVEN** una sesión MUERTA y que `nc` no está instalado
- **WHEN** el usuario la retoma
- **THEN** el sistema muestra un error que nombra `nc` y la sesión sigue MUERTA

#### Scenario: nc local sin soporte de sockets Unix
- **GIVEN** un `nc` local que no admite sockets Unix
- **WHEN** el usuario crea una sesión local
- **THEN** el sistema muestra un error que nombra `nc`
- **AND** no se lanza ningún proceso ni aparece ninguna fila nueva

#### Scenario: Sin emacsclient
- **GIVEN** que `emacsclient` no está instalado y el servidor de Emacs no está arrancado
- **WHEN** el usuario crea una sesión local
- **THEN** la sesión se lanza y sus estados se actualizan en el panel
- **AND** el servidor de Emacs sigue sin arrancar

### Requirement: Listar solo sesiones lanzadas desde Emacs
El panel SHALL listar exactamente las sesiones lanzadas desde Emacs con este sistema, vivas o muertas y aún registradas, en una lista plana sin agrupación jerárquica.

#### Scenario: Varias sesiones en proyectos distintos
- **GIVEN** tres sesiones lanzadas desde Emacs en dos proyectos distintos
- **WHEN** el usuario abre el panel
- **THEN** el panel muestra tres filas en una sola lista, sin secciones por proyecto

### Requirement: Estado observable de cada sesión
El sistema SHALL mantener para cada sesión uno de estos estados: NECESITA-PERMISO, TERMINÓ, TRABAJANDO, ESPERA o MUERTA, derivado de los eventos de Claude Code y del proceso, y reflejarlo en el panel en a lo sumo 1 segundo desde el evento.

#### Scenario: El usuario envía un prompt
- **WHEN** el usuario envía un prompt a una sesión
- **THEN** la sesión pasa a TRABAJANDO

#### Scenario: Claude pide permiso para una herramienta
- **GIVEN** una sesión en TRABAJANDO
- **WHEN** Claude Code pide al usuario permiso para continuar
- **THEN** la sesión pasa a NECESITA-PERMISO

#### Scenario: El usuario concede el permiso
- **GIVEN** una sesión en NECESITA-PERMISO
- **WHEN** el usuario responde y Claude Code continúa trabajando
- **THEN** la sesión vuelve a TRABAJANDO

#### Scenario: El usuario rechaza el permiso
- **GIVEN** una sesión en NECESITA-PERMISO
- **WHEN** el usuario rechaza el pedido de permiso
- **THEN** la sesión pasa a ESPERA

#### Scenario: El usuario interrumpe a Claude
- **GIVEN** una sesión en TRABAJANDO
- **WHEN** el usuario interrumpe el turno (Esc)
- **THEN** la sesión pasa a ESPERA

#### Scenario: El turno termina por un error
- **GIVEN** una sesión en TRABAJANDO
- **WHEN** el turno de Claude Code termina por un error de la API
- **THEN** la sesión pasa a TERMINÓ

#### Scenario: Claude termina su turno
- **GIVEN** una sesión en TRABAJANDO
- **WHEN** Claude Code termina de responder
- **THEN** la sesión pasa a TERMINÓ

#### Scenario: El usuario ya vio el resultado
- **GIVEN** una sesión en TERMINÓ
- **WHEN** el usuario visita el buffer de esa sesión
- **THEN** la sesión pasa a ESPERA

#### Scenario: Claude termina con el buffer a la vista
- **GIVEN** una sesión en TRABAJANDO cuyo buffer está en la ventana seleccionada
- **WHEN** Claude Code termina de responder
- **THEN** la sesión pasa directo a ESPERA

#### Scenario: Claude Code anuncia el fin de la sesión pero el proceso sigue vivo
- **GIVEN** una sesión viva
- **WHEN** Claude Code emite un fin de sesión (por ejemplo al limpiar o retomar otra conversación dentro del mismo proceso) y el proceso sigue ejecutándose
- **THEN** la sesión no pasa a MUERTA y sigue mostrando sus estados en la misma fila

#### Scenario: El usuario limpia la conversación
- **GIVEN** una sesión viva
- **WHEN** el usuario ejecuta `/clear` en esa sesión
- **THEN** la sesión no pasa a MUERTA y sigue mostrando sus estados en la misma fila

#### Scenario: Sesión recién creada
- **WHEN** se crea una sesión y aún no recibe ningún prompt
- **THEN** la sesión está en ESPERA

#### Scenario: El proceso termina
- **WHEN** el proceso de Claude Code de una sesión termina por cualquier causa
- **THEN** la sesión pasa a MUERTA

### Requirement: Orden por atención
El panel SHALL ordenar las sesiones por estado en este orden: NECESITA-PERMISO, TERMINÓ, TRABAJANDO, ESPERA, MUERTA; y, dentro de un mismo estado, por el cambio de estado más antiguo primero. Una sesión cuya operación espera una confirmación del usuario SHALL ordenarse junto a las de NECESITA-PERMISO.

#### Scenario: Una sesión pide permiso
- **GIVEN** el panel muestra sesiones en TRABAJANDO y ESPERA
- **WHEN** una sesión pasa a NECESITA-PERMISO
- **THEN** esa sesión aparece primera en el panel

#### Scenario: Empate de estado
- **GIVEN** dos sesiones en TERMINÓ, una desde hace 10 minutos y otra desde hace 1 minuto
- **WHEN** el usuario mira el panel
- **THEN** la de hace 10 minutos aparece antes

#### Scenario: Una operación espera confirmación
- **GIVEN** el panel muestra sesiones en TRABAJANDO y una sesión MUERTA que se está retomando
- **WHEN** la operación de esa sesión pasa a esperar una confirmación
- **THEN** esa sesión aparece delante de las de TRABAJANDO

### Requirement: Contenido de cada fila
Cada fila del panel SHALL mostrar el estado, el nombre, los tags, el tiempo transcurrido desde el último cambio de estado de la sesión, la herramienta en curso, los subagentes activos, el contexto usado, los worktrees del repo y el host.

#### Scenario: Fila de una sesión activa
- **GIVEN** una sesión local llamada "Fix parser" con tag `aoc-2026` que pasó a TRABAJANDO hace 10 segundos
- **WHEN** el usuario mira el panel
- **THEN** su fila muestra el estado TRABAJANDO, el nombre "Fix parser", el tag `aoc-2026`, un tiempo de unos 10 segundos y el host `local`

#### Scenario: Columna de worktrees en el encabezado
- **WHEN** el usuario abre el panel
- **THEN** el encabezado incluye la columna `WT`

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

### Requirement: Tags automáticos editables
Al crear una sesión, el sistema SHALL asignarle como tags el nombre de la raíz del proyecto que contiene el directorio de lanzamiento y, si el directorio de lanzamiento es distinto de esa raíz, también el nombre del directorio de lanzamiento. El usuario SHALL poder reemplazar los tags de una sesión.

#### Scenario: Lanzada en la raíz del proyecto
- **WHEN** se crea una sesión en `~/Projects/emacs-claude-manager`
- **THEN** sus tags son `emacs-claude-manager`

#### Scenario: Lanzada en una subcarpeta
- **WHEN** se crea una sesión en `~/Projects/emacs-claude-manager/lisp`
- **THEN** sus tags son `emacs-claude-manager` y `lisp`

#### Scenario: Lanzada fuera de un proyecto
- **WHEN** se crea una sesión en un directorio que no pertenece a ningún proyecto
- **THEN** su único tag es el nombre de ese directorio

#### Scenario: El usuario edita los tags
- **WHEN** el usuario cambia los tags de una sesión a `guix` y `urgente`
- **THEN** la fila muestra exactamente `guix` y `urgente`

### Requirement: Persistencia entre reinicios de Emacs
El sistema SHALL conservar, entre reinicios de Emacs, el registro de cada sesión con su identificador, el de su conversación, directorio, nombre manual, último título generado y tags.

#### Scenario: Reiniciar Emacs
- **GIVEN** una sesión renombrada a "diseño-estados" con tag `urgente`
- **WHEN** el usuario cierra y vuelve a abrir Emacs y abre el panel
- **THEN** la sesión aparece en estado MUERTA con nombre "diseño-estados" y tag `urgente`

#### Scenario: El nombre automático sobrevive al reinicio
- **GIVEN** una sesión sin nombre manual cuyo título generado es "Fix parser"
- **WHEN** el usuario reinicia Emacs y abre el panel
- **THEN** la sesión aparece MUERTA con el nombre "Fix parser"

#### Scenario: Registro ilegible
- **GIVEN** que el archivo de registro está corrupto o tiene un formato desconocido
- **WHEN** el usuario abre el panel
- **THEN** el panel se abre vacío e informa del problema
- **AND** el contenido original se conserva sin cambios en un archivo aparte, que el aviso nombra

### Requirement: Retomar sesiones muertas
El usuario SHALL poder retomar desde el panel una sesión MUERTA. Retomarla relanza Claude Code sobre la misma conversación, en el mismo directorio, conservando su nombre y sus tags.

#### Scenario: Retomar tras reiniciar Emacs
- **GIVEN** una sesión MUERTA llamada "diseño-estados"
- **WHEN** el usuario la retoma desde el panel
- **THEN** se abre una terminal con la misma conversación de Claude Code
- **AND** la fila sigue llamándose "diseño-estados" y pasa a ESPERA

### Requirement: Terminar y olvidar sesiones
El usuario SHALL poder terminar una sesión viva desde el panel y SHALL poder eliminar del registro una sesión MUERTA. Ambas acciones MUST pedir confirmación.

#### Scenario: Terminar una sesión viva
- **WHEN** el usuario pide terminar una sesión viva y confirma
- **THEN** el proceso de Claude Code termina y la sesión pasa a MUERTA

#### Scenario: Olvidar una sesión muerta
- **WHEN** el usuario pide eliminar una sesión MUERTA y confirma
- **THEN** la sesión desaparece del panel y del registro

#### Scenario: El usuario cancela
- **WHEN** el usuario pide terminar una sesión y no confirma
- **THEN** la sesión sigue igual

### Requirement: Comandos con teclas de una sola pulsación
El panel SHALL ofrecer comandos de una tecla al estilo magit: abrir el buffer de la sesión, crear, renombrar, editar tags, terminar, retomar, refrescar, moverse entre filas y mostrar un menú con todos los comandos disponibles.

#### Scenario: Abrir una sesión
- **WHEN** el usuario pulsa la tecla de abrir sobre una fila de una sesión viva
- **THEN** se muestra el buffer de terminal de esa sesión

#### Scenario: Menú de ayuda
- **WHEN** el usuario pulsa la tecla de ayuda en el panel
- **THEN** se muestra un menú con todos los comandos del panel y sus teclas

### Requirement: Emacs no se bloquea
Recibir eventos de las sesiones, actualizar el panel y ejecutar las acciones del usuario sobre las sesiones (crear, retomar, terminar) MUST NOT bloquear la interacción del usuario con Emacs de forma perceptible, y el procesamiento de cada evento MUST NOT demorar a Claude Code más de 50 ms. Las esperas a procesos externos (`claude`, `ssh`) y los plazos MUST correr sin que Emacs espere activamente.

#### Scenario: Varias sesiones trabajando a la vez
- **GIVEN** cuatro sesiones en TRABAJANDO que generan eventos continuamente
- **WHEN** el usuario edita un archivo en otro buffer
- **THEN** la edición responde sin pausas perceptibles

#### Scenario: Retomar una sesión con `claude` lento
- **GIVEN** una sesión MUERTA local y un `claude` que tarda varios segundos en responder a la consulta de sesiones en segundo plano
- **WHEN** el usuario la retoma desde el panel
- **THEN** el comando vuelve al instante y el usuario puede seguir editando en otro buffer sin pausas perceptibles mientras dura la consulta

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

### Requirement: Operación en curso visible
Mientras se crea, retoma o termina una sesión, su fila SHALL mostrar la operación en curso (INICIANDO, RETOMANDO, DETENIENDO o CONFIRMAR) en lugar del estado, sin cambiar el estado de la sesión. La operación MUST NOT guardarse en el registro.

#### Scenario: Retomar muestra la operación
- **GIVEN** una sesión MUERTA
- **WHEN** el usuario la retoma y el sistema aún consulta si la conversación sigue activa
- **THEN** la fila muestra RETOMANDO
- **AND** al lanzarse Claude Code la fila pasa a ESPERA

#### Scenario: Emacs se cierra a mitad de una operación
- **GIVEN** una sesión MUERTA que se está retomando
- **WHEN** Emacs se cierra antes de lanzar Claude Code y el usuario vuelve a abrir el panel
- **THEN** la sesión aparece MUERTA y se puede retomar

### Requirement: Fila provisional al crear
Al crear una sesión, el panel SHALL mostrar al instante una fila en INICIANDO. La sesión MUST guardarse en el registro solo cuando Claude Code se lanza. Si la creación falla o se cancela, la fila SHALL desaparecer.

#### Scenario: Creación correcta
- **WHEN** el usuario crea una sesión en un directorio válido
- **THEN** aparece una fila en INICIANDO al instante
- **AND** al lanzarse Claude Code la fila pasa a ESPERA y la sesión queda en el registro

#### Scenario: La creación falla
- **GIVEN** una creación en curso
- **WHEN** la creación falla
- **THEN** se muestra el error, la fila desaparece y el registro no contiene la sesión

### Requirement: Confirmación pausada
Cuando una operación necesita una decisión del usuario que solo se conoce a mitad de camino, la operación SHALL pausarse en CONFIRMAR y avisar en el área de eco, sin abrir el minibuffer por sí sola. Retomar sobre esa fila SHALL hacer la pregunta en el minibuffer; terminar sobre ella SHALL cancelarla. Una pausa sin respuesta SHALL caducar y cancelar la operación.

#### Scenario: La conversación sigue en segundo plano
- **GIVEN** una sesión MUERTA cuya conversación sigue en segundo plano y la opción de detenerla al retomar en su valor por defecto
- **WHEN** el usuario la retoma
- **THEN** la fila pasa a CONFIRMAR y un mensaje en el área de eco dice qué se pide y con qué tecla se responde
- **AND** el minibuffer no se abre hasta que el usuario pulsa la tecla de retomar sobre la fila

#### Scenario: El usuario confirma
- **GIVEN** una fila en CONFIRMAR
- **WHEN** el usuario pulsa la tecla de retomar sobre ella y responde que sí
- **THEN** la operación continúa desde donde se pausó

#### Scenario: El usuario rechaza
- **GIVEN** una fila en CONFIRMAR
- **WHEN** el usuario pulsa la tecla de retomar sobre ella y responde que no
- **THEN** la operación termina con el mismo mensaje de rechazo que antes y la sesión sigue MUERTA

#### Scenario: La pausa caduca
- **GIVEN** una fila en CONFIRMAR
- **WHEN** pasa el tiempo de caducidad sin respuesta
- **THEN** la operación se cancela, la fila vuelve a su estado y no se lanza nada

#### Scenario: La opción decide sin preguntar
- **GIVEN** la opción de detener la conversación activa al retomar fijada en detener siempre o en no detener nunca
- **WHEN** el usuario retoma una sesión cuya conversación sigue activa
- **THEN** la operación no se pausa y sigue el valor de la opción

### Requirement: Una operación por sesión
El sistema MUST NOT ejecutar dos operaciones a la vez sobre la misma sesión. Una nueva petición sobre una sesión con una operación en curso SHALL rechazarse con un mensaje, salvo la de terminar, que SHALL cancelar la operación y detener sus procesos.

#### Scenario: Retomar dos veces
- **GIVEN** una sesión que se está retomando
- **WHEN** el usuario pide retomarla otra vez
- **THEN** se muestra un mensaje que dice que la operación sigue en curso y no se lanza un segundo proceso

#### Scenario: Cancelar una operación en curso
- **GIVEN** una sesión que se está retomando
- **WHEN** el usuario pide terminarla
- **THEN** la operación se cancela, sus procesos auxiliares terminan, no se lanza Claude Code y la sesión sigue MUERTA

### Requirement: Errores de operaciones asíncronas
Un error que ocurra después de que el comando volvió SHALL mostrarse en el área de eco con el mismo texto que tenía cuando el error se señalaba de forma síncrona, y la fila SHALL mostrarlo en su tooltip hasta la siguiente acción sobre ella. Los errores detectables antes de empezar la operación SHALL seguir señalándose al instante.

#### Scenario: El host no responde al retomar
- **GIVEN** una sesión remota MUERTA cuyo host no responde
- **WHEN** el usuario la retoma y se agota el tiempo del preflight
- **THEN** el área de eco muestra el mensaje de host que no respondió y la sesión sigue MUERTA
- **AND** el tooltip de la fila muestra ese mensaje

#### Scenario: Error inmediato
- **WHEN** el usuario pide retomar una sesión que no está MUERTA
- **THEN** el error se señala al instante y no empieza ninguna operación

### Requirement: Retomar una sesión que sigue en segundo plano
Si la conversación de una sesión local MUERTA está en una sesión en segundo plano de Claude Code en esta máquina, el sistema MUST NOT lanzar Claude Code sobre ella sin antes detenerla. Según la opción `claude-manager-resume-stop-running`, SHALL ofrecer detenerla (`ask`), detenerla sin preguntar (`t`) o no detenerla (`nil`).

#### Scenario: La conversación está en segundo plano
- **GIVEN** una sesión local MUERTA cuya conversación está en una sesión en segundo plano de Claude Code con id corto `51fa75a2`
- **WHEN** el usuario la retoma desde el panel
- **THEN** el sistema pregunta si detener la sesión en segundo plano `51fa75a2` para retomarla aquí

#### Scenario: El usuario rechaza detenerla
- **GIVEN** una sesión local MUERTA cuya conversación está en una sesión en segundo plano con id corto `51fa75a2`
- **WHEN** el usuario la retoma y responde que no
- **THEN** el sistema muestra un mensaje que dice que la conversación sigue en segundo plano y que se abre con `claude attach 51fa75a2`
- **AND** no se lanza Claude Code, la sesión en segundo plano sigue en marcha y la sesión sigue MUERTA

#### Scenario: El usuario acepta detenerla
- **GIVEN** una sesión local MUERTA cuya conversación está en una sesión en segundo plano
- **WHEN** el usuario la retoma y responde que sí
- **THEN** la sesión en segundo plano se detiene antes de lanzar Claude Code
- **AND** se abre una terminal con la misma conversación, la fila conserva su nombre y sus tags y pasa a ESPERA

#### Scenario: Detenerla sin preguntar
- **GIVEN** la opción `claude-manager-resume-stop-running` vale `t` y una sesión local MUERTA cuya conversación está en una sesión en segundo plano
- **WHEN** el usuario la retoma
- **THEN** no se pregunta nada, la sesión en segundo plano se detiene y después se abre una terminal con la misma conversación

#### Scenario: No detenerla nunca
- **GIVEN** la opción `claude-manager-resume-stop-running` vale `nil` y una sesión local MUERTA cuya conversación está en una sesión en segundo plano con id corto `51fa75a2`
- **WHEN** el usuario la retoma
- **THEN** no se pregunta nada y el sistema muestra el mensaje que dice que la conversación sigue en segundo plano y que se abre con `claude attach 51fa75a2`
- **AND** no se lanza Claude Code, la sesión en segundo plano sigue en marcha y la sesión sigue MUERTA

#### Scenario: No se detiene a tiempo
- **GIVEN** una sesión local MUERTA cuya conversación está en una sesión en segundo plano que no se detiene en 10 segundos
- **WHEN** el usuario la retoma y acepta detenerla
- **THEN** el sistema muestra un mensaje que dice que no pudo detenerla
- **AND** no se lanza Claude Code y la sesión sigue MUERTA

#### Scenario: Sin sesión en segundo plano de esa conversación
- **GIVEN** una sesión local MUERTA y ninguna sesión en segundo plano de su conversación, o un `claude` que no informa de ellas
- **WHEN** el usuario la retoma
- **THEN** no se pregunta nada y la sesión se retoma como siempre

### Requirement: Retomar la continuación de una conversación local
Si Claude Code continuó la conversación de una sesión local MUERTA en otra conversación, como hace `/background`, el sistema SHALL tratar esa continuación como la conversación de la sesión: comprueba si sigue en segundo plano y es la que se retoma. Si la continuación no tiene ningún turno, SHALL retomarse la conversación anterior.

#### Scenario: La continuación sigue en segundo plano
- **GIVEN** una sesión local que el usuario pasó a segundo plano con `/background`, cuya continuación sigue en marcha con id corto `e39f6161`
- **WHEN** el usuario la retoma
- **THEN** el sistema pregunta si detener la sesión en segundo plano `e39f6161` para retomarla aquí

#### Scenario: Retomar con lo hecho en segundo plano
- **GIVEN** una sesión local pasada a segundo plano con `/background`, en cuya continuación hubo al menos un turno
- **WHEN** el usuario la retoma y acepta detener la sesión en segundo plano
- **THEN** se abre una terminal con la conversación entera, incluido lo hecho en segundo plano
- **AND** la fila conserva su nombre y sus tags, y las siguientes veces que se retome parte de esa conversación

#### Scenario: La continuación ya terminó
- **GIVEN** una sesión local MUERTA cuya continuación tiene turnos y ya no está en segundo plano
- **WHEN** el usuario la retoma
- **THEN** no se pregunta nada y se abre una terminal con la continuación

#### Scenario: La continuación no tiene turnos
- **GIVEN** una sesión local pasada a segundo plano con `/background`, sin ningún turno en la continuación
- **WHEN** el usuario la retoma y acepta detener la sesión en segundo plano
- **THEN** la sesión en segundo plano se detiene y se abre una terminal con la conversación anterior

#### Scenario: Primer turno mientras la pregunta está abierta
- **GIVEN** la pregunta para detener una continuación que no tenía turnos al empezar a retomar
- **WHEN** la continuación completa su primer turno y después el usuario responde que sí
- **THEN** se abre una terminal con la continuación, incluido ese turno

#### Scenario: El usuario siguió en la conversación anterior
- **GIVEN** una sesión local MUERTA cuya conversación tiene turnos posteriores a su paso a segundo plano
- **WHEN** el usuario la retoma
- **THEN** se retoma esa conversación y no la continuación

#### Scenario: El usuario rechaza detener la continuación
- **GIVEN** una sesión local MUERTA cuya continuación sigue en segundo plano
- **WHEN** el usuario la retoma y responde que no
- **THEN** no se lanza Claude Code, la continuación sigue en marcha y la sesión sigue MUERTA
- **AND** si la vuelve a retomar, el sistema pregunta otra vez

#### Scenario: Transcript ilegible
- **GIVEN** una sesión local MUERTA cuyo transcript no existe o no se puede leer
- **WHEN** el usuario la retoma
- **THEN** se retoma la conversación guardada, sin error por esa causa

### Requirement: Opción para detener la conversación activa al retomar
El usuario SHALL poder elegir con la opción personalizable `claude-manager-resume-stop-running` qué ocurre al retomar una sesión MUERTA cuya conversación sigue en marcha: `ask` pregunta antes de detenerla, `t` la detiene sin preguntar y `nil` no la detiene nunca. El valor por defecto MUST ser `ask`.

#### Scenario: Valor por defecto
- **GIVEN** que el usuario no ha cambiado la opción `claude-manager-resume-stop-running`
- **WHEN** retoma una sesión MUERTA cuya conversación sigue en una sesión en segundo plano
- **THEN** el sistema pregunta antes de detenerla

#### Scenario: Cambiar la opción con customize
- **WHEN** el usuario abre `customize-option` sobre `claude-manager-resume-stop-running`
- **THEN** puede elegir entre preguntar, detener sin preguntar y no detener nunca, dentro del grupo `claude-manager`

### Requirement: Las bifurcaciones no afectan a la fila
Los eventos de una bifurcación en segundo plano, como la que crea `/fork`, MUST NOT cambiar el estado, el título ni la conversación guardada de la sesión de la que salió, sea local o remota. Los cambios de conversación dentro de la terminal de la sesión SHALL seguir actualizando la fila, también cuando Claude Code ejecuta esa conversación en segundo plano. Si no se puede saber si un evento viene de una bifurcación, SHALL aplicarse.

#### Scenario: Bifurcar y seguir en la original
- **GIVEN** una sesión viva en ESPERA cuyo usuario ejecuta `/fork` con un mensaje
- **WHEN** la bifurcación trabaja y termina en segundo plano
- **THEN** la fila conserva su estado y su título

#### Scenario: Retomar tras bifurcar
- **GIVEN** una sesión cuyo usuario ejecutó `/fork` y que después murió sin más mensajes
- **WHEN** el usuario la retoma
- **THEN** se abre la conversación original y no la bifurcación

#### Scenario: Volver de la vista de agentes
- **GIVEN** una sesión viva cuyo usuario abrió la vista de agentes con `←`, lo que la pasa a segundo plano, y volvió a ella en la misma terminal
- **WHEN** el usuario envía un mensaje y Claude Code termina de responder
- **THEN** la fila pasa por TRABAJANDO y termina en TERMINÓ o ESPERA
- **AND** la conversación guardada es la que está en la terminal

#### Scenario: Pasar a segundo plano con un mensaje
- **GIVEN** una sesión que el usuario pasó a segundo plano con `/background` y un mensaje
- **WHEN** la copia trabaja y termina
- **THEN** la fila sigue en MUERTA
- **AND** al retomarla, el sistema encuentra la copia y ofrece detenerla si sigue en segundo plano

#### Scenario: Limpiar la conversación
- **GIVEN** una sesión viva
- **WHEN** el usuario ejecuta `/clear` y envía un mensaje
- **THEN** la conversación guardada pasa a ser la nueva

#### Scenario: Datos de la sesión en segundo plano ilegibles
- **GIVEN** una sesión en segundo plano cuyo `state.json` no existe o no se puede leer
- **WHEN** Claude Code emite un evento
- **THEN** el evento llega al panel

#### Scenario: Emacs abierto desde una bifurcación
- **GIVEN** un Emacs cuyo entorno tiene la variable `CLAUDE_JOB_DIR` de una bifurcación
- **WHEN** el usuario crea una sesión local y Claude Code termina de responder
- **THEN** los eventos de la sesión llegan al panel

### Requirement: Los agentes de la vista de agentes no afectan a la fila
Los eventos de un agente lanzado desde la vista de agentes de Claude Code, abierta en la terminal de una sesión, MUST NOT cambiar el estado, el título ni la conversación guardada de esa sesión, sea local o remota. La sesión SHALL seguir actualizando su fila cuando el usuario vuelve a ella. Si no se puede saber si un evento viene de uno de esos agentes, SHALL aplicarse.

#### Scenario: Lanzar un agente desde la vista
- **GIVEN** una sesión viva cuyo usuario abrió la vista de agentes con `←`
- **WHEN** el usuario lanza ahí un agente nuevo, y el agente trabaja y termina
- **THEN** sus eventos no cambian el estado de la fila ni su conversación guardada

#### Scenario: Volver a la sesión tras lanzar un agente
- **GIVEN** una sesión desde cuya vista de agentes se lanzó un agente
- **WHEN** el usuario vuelve a la sesión, envía un mensaje y Claude Code termina de responder
- **THEN** la fila pasa por TRABAJANDO y termina en TERMINÓ o ESPERA
- **AND** la conversación guardada es la de la sesión y no la del agente

#### Scenario: Retomar tras lanzar un agente
- **GIVEN** una sesión desde cuya vista de agentes se lanzó un agente y que después murió
- **WHEN** el usuario la retoma
- **THEN** se abre la conversación de la sesión y no la del agente

#### Scenario: Solo una de las señales indica un agente
- **GIVEN** una sesión en segundo plano cuyos datos la señalan como agente en un campo pero no en el otro
- **WHEN** Claude Code emite un evento
- **THEN** el evento llega al panel
