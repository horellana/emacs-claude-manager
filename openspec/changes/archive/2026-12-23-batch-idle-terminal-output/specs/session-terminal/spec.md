# Spec Delta

## MODIFIED Requirements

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

## ADDED Requirements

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
