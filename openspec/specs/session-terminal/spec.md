# session-terminal Specification

## Purpose

Define la terminal de Emacs donde corre cada sesión de Claude Code, local o remota: que Claude Code dibuje exactamente en el espacio que la ventana le da, las teclas propias del buffer y cómo se llama ese buffer.

## Requirements

### Requirement: Tamaño de la terminal igual al de la ventana
El número de filas y columnas que ve el proceso de Claude Code SHALL ser igual al de la terminal de Emacs que lo dibuja, y este SHALL ajustarse a la ventana que muestra el buffer de la sesión, también cuando solo cambia el alto. En una sesión remota, el tamaño SHALL llegar al proceso en el host remoto. Cuando el buffer de una sesión no se muestra en ninguna ventana, el proceso MAY conservar el último tamaño.

#### Scenario: Cambiar solo el alto de la ventana
- **GIVEN** una sesión viva mostrada en una ventana
- **WHEN** el usuario divide la ventana horizontalmente o la vuelve a unir, sin cambiar su ancho
- **THEN** el proceso de Claude Code ve el nuevo número de filas
- **AND** el número de filas que ve el proceso es igual al de la terminal de Emacs

#### Scenario: Sesión remota
- **GIVEN** una sesión viva en `/ssh:mac:/Users/hector/proyecto` mostrada en una ventana
- **WHEN** cambia el alto o el ancho de esa ventana
- **THEN** el proceso de Claude Code en `mac` ve las mismas filas y columnas que la terminal de Emacs

#### Scenario: Primera vez que se muestra una sesión creada sin mostrar
- **GIVEN** una sesión creada desde el panel cuyo buffer todavía no se ha mostrado
- **WHEN** el usuario abre su buffer en una ventana
- **THEN** el proceso de Claude Code ve el tamaño de esa ventana, sin que el usuario tenga que redimensionarla

#### Scenario: La línea de estado queda visible
- **GIVEN** una sesión mostrada en una ventana
- **WHEN** Claude Code dibuja su input y la línea de estado debajo
- **THEN** ambas quedan dentro de la ventana, en las últimas filas

### Requirement: Teclas propias del buffer de una sesión
En el buffer de una sesión, `S-RET` SHALL insertar un salto de línea en el input de Claude Code sin enviarlo, y `C-g` SHALL enviar Esc a Claude Code. Las demás teclas SHALL llegar a Claude Code como en la terminal.

#### Scenario: Salto de línea con S-RET
- **GIVEN** el buffer de una sesión viva con texto escrito en el input de Claude Code
- **WHEN** el usuario pulsa `S-RET` y luego escribe más texto
- **THEN** el input contiene ambas líneas y no se ha enviado
- **AND** la sesión no pasa a TRABAJANDO

#### Scenario: RET envía el input
- **GIVEN** el buffer de una sesión viva con texto escrito en el input
- **WHEN** el usuario pulsa `RET`
- **THEN** Claude Code recibe el prompt y la sesión pasa a TRABAJANDO

#### Scenario: C-g envía Esc
- **GIVEN** una sesión viva en TRABAJANDO cuyo buffer está seleccionado
- **WHEN** el usuario pulsa `C-g`
- **THEN** Claude Code recibe Esc e interrumpe el turno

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

### Requirement: Terminal sin dependencia de claude-code.el
El sistema SHALL crear, mostrar y terminar la terminal de cada sesión sin necesitar el paquete claude-code.el. Las sesiones creadas por claude-manager MUST NOT verse afectadas por la configuración ni por el estado de claude-code.el si el usuario lo tiene instalado.

#### Scenario: Emacs sin claude-code.el
- **GIVEN** un Emacs con claude-manager y eat, sin claude-code.el instalado
- **WHEN** el usuario crea, abre, termina y retoma una sesión
- **THEN** todo funciona igual que con claude-code.el instalado

#### Scenario: claude-code.el instalado y en uso
- **GIVEN** claude-code.el instalado con `claude-code-optimize-window-resize` activa y una sesión de claude-code.el abierta
- **WHEN** el usuario cambia solo el alto de la ventana de una sesión de claude-manager
- **THEN** el proceso de esa sesión ve el nuevo número de filas

### Requirement: Historial completo de la terminal
La terminal de una sesión SHALL conservar todo lo que Claude Code ha escrito desde que arrancó, sin descartar líneas antiguas, mientras el buffer exista.

#### Scenario: Conversación larga
- **GIVEN** una sesión cuya salida supera varias veces el alto de la ventana
- **WHEN** el usuario sube hasta el principio del buffer
- **THEN** ve la primera salida de Claude Code de esa sesión

### Requirement: Sin trabajo de dibujo sobrante
La terminal de una sesión SHALL mostrar cada salida de Claude Code en cuanto Emacs la lee o, si está en reposo, junto con las demás de un mismo intervalo de agrupación. MUST NOT dejar programado trabajo posterior que vuelva a dibujar Emacs sin que haya salida nueva, tanto si el buffer de la sesión se ve como si no. El sistema MUST NOT cambiar el comportamiento de las terminales eat que no son sesiones de claude-manager.

#### Scenario: Salida que se dibuja al leerla
- **GIVEN** una sesión viva con la que el usuario está interactuando, o con la agrupación desactivada
- **WHEN** Emacs lee una salida de Claude Code
- **THEN** el buffer de la sesión ya contiene esa salida al terminar la lectura
- **AND** no queda pendiente ningún trabajo de dibujo para esa salida

#### Scenario: Sesión quieta tras una salida
- **GIVEN** una sesión viva que acaba de recibir una salida
- **WHEN** pasan varios segundos sin salida nueva
- **THEN** la terminal de la sesión no hace que Emacs se vuelva a dibujar

#### Scenario: Sesión que no se ve
- **GIVEN** una sesión viva cuyo buffer no se muestra en ninguna ventana
- **WHEN** Claude Code escribe una salida y pasa el intervalo de agrupación
- **THEN** el buffer queda actualizado y no queda pendiente ningún trabajo de dibujo

#### Scenario: Salida repartida en varias lecturas
- **GIVEN** una sesión viva
- **WHEN** una salida larga llega a Emacs en varios trozos
- **THEN** el contenido final del buffer es el mismo que si hubiera llegado entera

#### Scenario: Otras terminales del usuario
- **GIVEN** una terminal eat abierta por el usuario fuera de claude-manager
- **WHEN** hay sesiones de claude-manager vivas
- **THEN** esa terminal conserva los tiempos de dibujo configurados por el usuario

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

### Requirement: Velocidad de la rueda
El usuario SHALL poder elegir cuántas líneas avanza Claude Code por cada muesca de la rueda en las sesiones a pantalla completa, locales y remotas. Por defecto SHALL ser 3. El valor SHALL aplicarse al crear o retomar una sesión, sin modificar la configuración global de Claude Code. Un valor que no sea un entero positivo SHALL tratarse como no fijar ninguna velocidad.

#### Scenario: Valor por defecto
- **GIVEN** un usuario que no ha configurado la velocidad de la rueda
- **WHEN** crea una sesión y gira la rueda una muesca sobre una conversación más larga que la ventana
- **THEN** la conversación avanza 3 líneas

#### Scenario: Valor elegido por el usuario
- **GIVEN** la velocidad de la rueda configurada en 5
- **WHEN** el usuario crea una sesión
- **THEN** Claude Code recibe la velocidad 5 para esa sesión

#### Scenario: Sesión remota
- **GIVEN** la velocidad de la rueda configurada en 5
- **WHEN** el usuario crea una sesión en `/ssh:mac:/Users/hector/proyecto`
- **THEN** el proceso de Claude Code en `mac` recibe la velocidad 5
- **AND** la configuración global de Claude Code en `mac` no cambia

#### Scenario: Retomar una sesión
- **GIVEN** una sesión MUERTA creada con la velocidad 3
- **WHEN** el usuario cambia la velocidad a 5 y retoma la sesión
- **THEN** Claude Code recibe la velocidad 5

#### Scenario: Sin velocidad fijada
- **GIVEN** la velocidad de la rueda configurada en `nil`
- **WHEN** el usuario crea una sesión
- **THEN** claude-manager no pasa ninguna velocidad a Claude Code
- **AND** vale la que el usuario tenga en su configuración de Claude Code, si la tiene

#### Scenario: Valor no válido
- **GIVEN** la velocidad de la rueda configurada en `0`, `-1`, `1.5` o `"3"`
- **WHEN** el usuario crea una sesión
- **THEN** la sesión se lanza sin que claude-manager pase ninguna velocidad

### Requirement: Salida agrupada en reposo
Cuando el usuario no ha interactuado hace poco con la terminal de una sesión, el sistema SHALL agrupar su salida y mostrarla como mucho una vez por intervalo, se vea o no su buffer. Ninguna salida SHALL esperar más de un intervalo. El intervalo SHALL ser configurable, 0,2 s por defecto, y el usuario SHALL poder desactivar la agrupación. Un cambio de la opción SHALL valer también para las sesiones ya abiertas.

#### Scenario: Indicador animado
- **GIVEN** una sesión en reposo con el intervalo por defecto
- **WHEN** Claude Code escribe un fotograma pequeño 20 veces por segundo
- **THEN** la terminal se actualiza unas 5 veces por segundo
- **AND** muestra siempre un fotograma con no más de 0,2 s de retraso

#### Scenario: Agrupación desactivada
- **GIVEN** una sesión abierta y en reposo
- **WHEN** el usuario desactiva la agrupación y Claude Code escribe
- **THEN** la salida se muestra en cuanto Emacs la lee, sin reiniciar la sesión

### Requirement: Respuesta inmediata al interactuar
Tras una tecla, un pegado o un clic que el usuario envía a la terminal de una sesión, el sistema SHALL mostrar la salida de esa sesión en cuanto Emacs la lee, hasta un segundo después de la última entrada. Interactuar con una sesión MUST NOT cambiar la agrupación de las demás.

#### Scenario: Primera tecla con salida pendiente
- **GIVEN** una sesión en reposo con salida leída que todavía no se muestra
- **WHEN** el usuario pulsa una tecla y Claude Code responde con el eco
- **THEN** al leer el eco se muestran la salida pendiente y el eco, en ese orden

#### Scenario: Pegar o hacer clic
- **GIVEN** una sesión en reposo
- **WHEN** el usuario pega texto o hace clic en su terminal y Claude Code responde
- **THEN** la respuesta se muestra en cuanto Emacs la lee

#### Scenario: Vuelta al reposo
- **GIVEN** una sesión en la que el usuario acaba de escribir
- **WHEN** pasa más de un segundo sin entrada y Claude Code sigue escribiendo
- **THEN** la salida se vuelve a agrupar

#### Scenario: Otra sesión en reposo
- **GIVEN** dos sesiones con salida continua
- **WHEN** el usuario escribe en una
- **THEN** la salida de la otra sigue agrupada

### Requirement: Consultas de la terminal sin espera
Cuando Claude Code pide un dato a la terminal, como la posición del cursor o sus capacidades, el sistema SHALL contestar en cuanto Emacs lee la consulta, también en reposo y aunque la consulta llegue partida en dos lecturas.

#### Scenario: Consulta en reposo
- **GIVEN** una sesión en reposo con salida pendiente
- **WHEN** Claude Code pide la posición del cursor
- **THEN** recibe la respuesta sin esperar al intervalo
- **AND** la posición tiene en cuenta la salida pendiente

#### Scenario: Consulta partida
- **GIVEN** una sesión en reposo
- **WHEN** una consulta llega a Emacs en dos lecturas
- **THEN** se contesta al leer la segunda

### Requirement: Salida íntegra al agrupar
Agrupar la salida MUST NOT perder, duplicar ni reordenar nada de lo que Claude Code escribe, incluidos los títulos y las secuencias de escape o los caracteres partidos entre dos lecturas. Cuando el proceso termina, el buffer SHALL contener toda su salida.

#### Scenario: Mismo resultado con y sin agrupación
- **GIVEN** una salida con texto, colores, movimientos de cursor y títulos, cortada en puntos cualesquiera
- **WHEN** la misma salida llega a una sesión en reposo y a otra con la agrupación desactivada
- **THEN** el texto, los colores y los títulos recibidos son los mismos en las dos

#### Scenario: El proceso termina con salida pendiente
- **GIVEN** una sesión en reposo
- **WHEN** Claude Code escribe un último mensaje y termina en el acto
- **THEN** el buffer contiene ese mensaje

### Requirement: Sin temporizadores tras terminar
Cuando el proceso de una sesión termina o su buffer se mata, por cualquier vía y con o sin salida pendiente, el sistema MUST NOT dejar programado ningún trabajo de su terminal.

#### Scenario: Matar el buffer con salida pendiente
- **GIVEN** una sesión en reposo con salida leída que todavía no se muestra
- **WHEN** el usuario mata su buffer
- **THEN** no queda ningún temporizador de esa terminal

#### Scenario: Terminar la sesión sin salida pendiente
- **GIVEN** una sesión cuya salida ya se mostró toda
- **WHEN** el usuario la termina desde el panel, o Claude Code sale por su cuenta
- **THEN** no queda ningún temporizador de esa terminal
