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
Antes de crear o retomar una sesión, el sistema SHALL comprobar que están disponibles todos los programas externos que necesita. Si falta alguno, MUST negarse con un error que nombre los que faltan, sin lanzar Claude Code ni registrar nada.

#### Scenario: Falta un programa externo
- **GIVEN** que `jq` no está instalado
- **WHEN** el usuario crea una sesión
- **THEN** el sistema muestra un error que nombra `jq`
- **AND** no se lanza ningún proceso ni aparece ninguna fila nueva

#### Scenario: Retomar sin dependencias
- **GIVEN** una sesión MUERTA y que `emacsclient` no está instalado
- **WHEN** el usuario la retoma
- **THEN** el sistema muestra un error que nombra `emacsclient` y la sesión sigue MUERTA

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
El panel SHALL ordenar las sesiones por estado en este orden: NECESITA-PERMISO, TERMINÓ, TRABAJANDO, ESPERA, MUERTA; y, dentro de un mismo estado, por el cambio de estado más antiguo primero.

#### Scenario: Una sesión pide permiso
- **GIVEN** el panel muestra sesiones en TRABAJANDO y ESPERA
- **WHEN** una sesión pasa a NECESITA-PERMISO
- **THEN** esa sesión aparece primera en el panel

#### Scenario: Empate de estado
- **GIVEN** dos sesiones en TERMINÓ, una desde hace 10 minutos y otra desde hace 1 minuto
- **WHEN** el usuario mira el panel
- **THEN** la de hace 10 minutos aparece antes

### Requirement: Contenido de cada fila
Cada fila del panel SHALL mostrar el estado, el nombre, los tags, el tiempo transcurrido desde el último cambio de estado de la sesión, la herramienta en curso, los subagentes activos, el contexto usado y el host.

#### Scenario: Fila de una sesión activa
- **GIVEN** una sesión local llamada "Fix parser" con tag `aoc-2026` que pasó a TRABAJANDO hace 10 segundos
- **WHEN** el usuario mira el panel
- **THEN** su fila muestra el estado TRABAJANDO, el nombre "Fix parser", el tag `aoc-2026`, un tiempo de unos 10 segundos y el host `local`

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
El nombre de una sesión SHALL ser, en orden de prioridad: el nombre que le dio el usuario; si no hay, el título que Claude Code generó para la conversación; si no hay, el nombre del directorio de lanzamiento.

#### Scenario: Sesión nueva sin título todavía
- **WHEN** se crea una sesión en `~/Projects/cv-maker`
- **THEN** su nombre es `cv-maker`

#### Scenario: Claude genera un título
- **GIVEN** una sesión sin nombre manual
- **WHEN** Claude Code genera un título para la conversación
- **THEN** el nombre de la sesión pasa a ser ese título

#### Scenario: El usuario renombra la sesión
- **WHEN** el usuario renombra una sesión a "diseño-estados"
- **THEN** su nombre es "diseño-estados"
- **AND** sigue siéndolo aunque Claude Code genere o cambie su título

#### Scenario: El usuario borra el nombre manual
- **GIVEN** una sesión renombrada a "diseño-estados" cuyo título generado es "Fix parser"
- **WHEN** el usuario la renombra con un texto vacío
- **THEN** su nombre vuelve a ser "Fix parser"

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
Recibir eventos de las sesiones y actualizar el panel MUST NOT bloquear la interacción del usuario con Emacs de forma perceptible, y el procesamiento de cada evento MUST NOT demorar a Claude Code más de 50 ms.

#### Scenario: Varias sesiones trabajando a la vez
- **GIVEN** cuatro sesiones en TRABAJANDO que generan eventos continuamente
- **WHEN** el usuario edita un archivo en otro buffer
- **THEN** la edición responde sin pausas perceptibles
