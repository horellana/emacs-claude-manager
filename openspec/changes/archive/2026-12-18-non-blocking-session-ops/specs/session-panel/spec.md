## MODIFIED Requirements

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

## ADDED Requirements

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
