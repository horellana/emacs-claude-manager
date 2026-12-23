# remote-sessions Specification

## Purpose

Permite lanzar y administrar desde el panel del Emacs local sesiones de Claude Code que se ejecutan en otro host accesible por SSH, con el mismo comportamiento de estados, orden y persistencia que una sesión local.

## Requirements

### Requirement: Lanzar una sesión en un host remoto
Cuando el usuario crea una sesión en un directorio TRAMP `/ssh:<host>:<ruta>`, el sistema SHALL ejecutar el CLI `claude` sin modificar en ese host, en esa ruta y con la autenticación del usuario allí, mostrándolo en una terminal del Emacs local. El host remoto MUST NOT necesitar Emacs ni `emacsclient`.

#### Scenario: Crear una sesión remota
- **GIVEN** un host `mac` accesible por SSH con los programas remotos requeridos
- **WHEN** el usuario crea una sesión en `/ssh:mac:/Users/hector/proyecto`
- **THEN** se abre en el Emacs local un buffer de terminal con Claude Code ejecutándose en `/Users/hector/proyecto` del host `mac`
- **AND** la sesión aparece en el panel en ESPERA, junto a las sesiones locales y ordenada con ellas

#### Scenario: Remoto sin Emacs
- **GIVEN** un host remoto sin Emacs ni `emacsclient` instalados, con los demás programas requeridos
- **WHEN** el usuario crea allí una sesión
- **THEN** la sesión se lanza y sus estados se actualizan en el panel

#### Scenario: Ruta con caracteres especiales
- **WHEN** el usuario crea una sesión remota en un directorio cuyo nombre contiene espacios, comillas simples y `$`
- **THEN** Claude Code se ejecuta exactamente en ese directorio del host remoto

#### Scenario: Método TRAMP no soportado
- **WHEN** el usuario crea una sesión en un directorio TRAMP cuyo método no es `ssh` o que usa varios saltos
- **THEN** el sistema muestra un error que dice que ese tipo de ruta remota no está soportado
- **AND** no se lanza ningún proceso ni aparece ninguna fila nueva

### Requirement: Comprobación previa en el host remoto
Antes de crear o retomar una sesión remota, el sistema SHALL comprobar en el host remoto, con un tiempo límite, que el host responde, que el directorio existe y que están disponibles los programas remotos requeridos. Si algo falla, MUST negarse con un error que nombre el host y lo que falta, sin lanzar Claude Code ni registrar nada.

#### Scenario: Falta un programa en el remoto
- **GIVEN** un host remoto donde `jq` no está instalado
- **WHEN** el usuario crea una sesión en ese host
- **THEN** el sistema muestra un error que nombra el host y `jq`
- **AND** no se lanza ningún proceso ni aparece ninguna fila nueva

#### Scenario: nc sin soporte de sockets Unix
- **GIVEN** un host remoto cuyo `nc` no admite sockets Unix
- **WHEN** el usuario crea una sesión en ese host
- **THEN** el sistema muestra un error que nombra `nc`

#### Scenario: Programas fuera del PATH no interactivo
- **GIVEN** un host remoto donde `claude` solo está en el PATH de la shell de login del usuario
- **WHEN** el usuario crea una sesión en ese host
- **THEN** la comprobación encuentra `claude` y la sesión se lanza

#### Scenario: Host inalcanzable
- **GIVEN** un host remoto que no responde
- **WHEN** el usuario crea una sesión en ese host
- **THEN** en a lo sumo 10 segundos el sistema muestra un error que nombra el host
- **AND** no se lanza ningún proceso ni aparece ninguna fila nueva

#### Scenario: Directorio remoto inexistente
- **WHEN** el usuario crea una sesión en un directorio remoto que no existe
- **THEN** el sistema muestra un error que nombra ese directorio y no registra nada

#### Scenario: Retomar sin dependencias remotas
- **GIVEN** una sesión remota MUERTA cuyo host ya no tiene `nc`
- **WHEN** el usuario la retoma
- **THEN** el sistema muestra un error que nombra `nc` y la sesión sigue MUERTA

### Requirement: Autenticación de Claude Code en el remoto
Antes de crear o retomar una sesión remota, el sistema SHALL comprobar que Claude Code tiene una sesión iniciada en el host remoto. Si el host necesita una contraseña para desbloquear las credenciales del usuario (el llavero de macOS), el sistema SHALL pedirla en el minibuffer con entrada oculta. La contraseña MUST NOT aparecer en los argumentos de ningún proceso, MUST NOT escribirse en disco y MUST NOT mostrarse en el buffer de la terminal. Solo puede recordarse en memoria, con caducidad.

#### Scenario: Llavero ya desbloqueado
- **GIVEN** un host macOS con la sesión gráfica del usuario abierta y Claude Code con la sesión iniciada
- **WHEN** el usuario crea una sesión en ese host
- **THEN** la sesión se lanza sin pedir ninguna contraseña

#### Scenario: Llavero bloqueado
- **GIVEN** un host macOS cuyo llavero está bloqueado
- **WHEN** el usuario crea una sesión en ese host
- **THEN** el sistema pide la contraseña del host en el minibuffer sin mostrarla
- **AND** con la contraseña correcta, la sesión se lanza con Claude Code autenticado

#### Scenario: Contraseña incorrecta
- **GIVEN** un host macOS cuyo llavero está bloqueado
- **WHEN** el usuario escribe una contraseña incorrecta
- **THEN** el sistema muestra un error que nombra el host
- **AND** no se lanza ningún proceso, no aparece ninguna fila nueva y esa contraseña no queda recordada

#### Scenario: Contraseña recordada
- **GIVEN** el usuario escribió correctamente la contraseña de un host hace menos que el tiempo de caducidad
- **WHEN** crea o retoma otra sesión en ese host con el llavero bloqueado
- **THEN** la sesión se lanza sin volver a pedirla

#### Scenario: Claude Code sin sesión iniciada en el remoto
- **GIVEN** un host donde Claude Code no tiene ninguna sesión iniciada y no hay llavero que desbloquear
- **WHEN** el usuario crea una sesión en ese host
- **THEN** el sistema muestra un error que dice que Claude Code no tiene la sesión iniciada en ese host
- **AND** no se lanza ningún proceso ni aparece ninguna fila nueva

### Requirement: Eventos de sesiones remotas
Los eventos de hooks de una sesión remota SHALL llegar al Emacs local y producir los mismos estados y tiempos que en una sesión local. El canal de vuelta MUST ser accesible solo para el usuario en el host remoto y MUST existir solo mientras dura la sesión. Lo que el canal expone en el host MUST ser el canal de eventos propio del sistema, nunca el servidor de Emacs.

#### Scenario: Claude termina su turno en el remoto
- **GIVEN** una sesión remota en TRABAJANDO
- **WHEN** Claude Code termina de responder en el host remoto
- **THEN** en a lo sumo 1 segundo la sesión pasa a TERMINÓ en el panel local

#### Scenario: Claude pide permiso en el remoto
- **GIVEN** una sesión remota en TRABAJANDO
- **WHEN** Claude Code pide permiso para una herramienta
- **THEN** la sesión pasa a NECESITA-PERMISO y aparece primera en el panel

#### Scenario: Otro usuario del remoto
- **GIVEN** una sesión remota viva
- **WHEN** otro usuario del host remoto intenta conectarse al canal de eventos de esa sesión
- **THEN** el sistema operativo remoto le niega el acceso

#### Scenario: Dos sesiones en el mismo host
- **GIVEN** dos sesiones remotas vivas en el mismo host y el mismo directorio
- **WHEN** cada una genera eventos
- **THEN** cada evento cambia solo el estado de su propia sesión

#### Scenario: Canal de una ejecución anterior
- **GIVEN** una sesión remota cuya conexión anterior se cortó dejando restos de su canal en el remoto
- **WHEN** el usuario la retoma
- **THEN** la sesión se lanza y sus eventos llegan al panel

#### Scenario: Un proceso del host intenta ejecutar código en Emacs
- **GIVEN** una sesión remota viva
- **WHEN** un proceso del mismo usuario en el host envía Lisp o un mensaje del protocolo de `server.el` por el canal reenviado
- **THEN** el Emacs local no evalúa nada y la conexión se cierra

### Requirement: Configuración de Claude Code intacta en el remoto
El sistema MUST NOT modificar la configuración global de Claude Code del usuario en el host remoto, y MUST NOT instalar archivos en el remoto fuera de los que necesita el canal de eventos de las sesiones vivas.

#### Scenario: La configuración global remota queda intacta
- **GIVEN** el archivo de configuración global de Claude Code del usuario en el host remoto
- **WHEN** el usuario crea, usa, termina y retoma sesiones remotas
- **THEN** ese archivo no cambia

#### Scenario: Sesiones remotas lanzadas fuera de Emacs
- **WHEN** el usuario ejecuta `claude` en el host remoto fuera de Emacs mientras hay sesiones remotas en el panel
- **THEN** esa sesión no aparece en el panel y no envía eventos a Emacs

### Requirement: Nombre y tags de una sesión remota
Una sesión remota SHALL seguir la misma prioridad de nombre que una local, leyendo el título generado del transcript en el host remoto como mejor esfuerzo. Sus tags automáticos SHALL calcularse en el remoto, tomando como raíz de proyecto la raíz del repositorio git que contiene el directorio.

#### Scenario: Título generado en el remoto
- **GIVEN** una sesión remota sin nombre manual
- **WHEN** Claude Code genera un título para la conversación en el host remoto
- **THEN** el nombre de la sesión pasa a ser ese título

#### Scenario: Título remoto no disponible
- **GIVEN** una sesión remota sin nombre manual
- **WHEN** el transcript remoto no se puede leer o el host deja de responder
- **THEN** la sesión conserva el nombre del directorio y el panel sigue funcionando

#### Scenario: Tags en una subcarpeta de un repositorio remoto
- **WHEN** se crea una sesión en `/ssh:mac:/Users/hector/proyecto/lisp`, dentro del repositorio git `/Users/hector/proyecto`
- **THEN** sus tags son `proyecto` y `lisp`

#### Scenario: Directorio remoto fuera de un repositorio
- **WHEN** se crea una sesión en un directorio remoto que no pertenece a ningún repositorio git
- **THEN** su único tag es el nombre de ese directorio

### Requirement: Pérdida de la conexión
Si una sesión remota termina porque se perdió la conexión SSH, la sesión SHALL pasar a MUERTA y su fila SHALL indicar que la causa fue la conexión, de forma distinguible de una salida normal de Claude Code.

#### Scenario: Se corta la red
- **GIVEN** una sesión remota viva
- **WHEN** se pierde la conexión con el host remoto
- **THEN** en a lo sumo 60 segundos la sesión pasa a MUERTA
- **AND** su fila indica que se perdió la conexión

#### Scenario: Claude termina normalmente
- **GIVEN** una sesión remota viva
- **WHEN** el usuario sale de Claude Code con `/exit`
- **THEN** la sesión pasa a MUERTA sin indicar pérdida de conexión

#### Scenario: Terminar una sesión remota
- **WHEN** el usuario termina desde el panel una sesión remota viva y confirma
- **THEN** el proceso de Claude Code en el host remoto termina y la sesión pasa a MUERTA
- **AND** en a lo sumo 15 segundos no queda en el host remoto ningún proceso de esa sesión ni su canal de eventos

### Requirement: Retomar una sesión remota
El usuario SHALL poder retomar una sesión remota MUERTA, lo que relanza Claude Code en el mismo host y directorio sobre la misma conversación. Si en el host remoto sigue vivo un proceso de Claude Code de esa misma conversación, el sistema MUST NOT lanzar un segundo proceso sin antes terminar ese. Según la opción `claude-manager-resume-stop-running`, SHALL ofrecer al usuario terminarlo y retomar (`ask`, por defecto), terminarlo sin preguntar (`t`) o no terminarlo nunca (`nil`).

#### Scenario: Retomar tras un corte
- **GIVEN** una sesión remota MUERTA por pérdida de conexión, sin proceso de Claude Code vivo en el remoto
- **WHEN** el usuario la retoma
- **THEN** se abre una terminal con la misma conversación en el mismo host y directorio
- **AND** la fila conserva su nombre y sus tags y pasa a ESPERA

#### Scenario: La conversación sigue viva en el remoto
- **GIVEN** una sesión remota MUERTA cuyo proceso de Claude Code sigue ejecutándose en el host remoto
- **WHEN** el usuario la retoma
- **THEN** el sistema pregunta si terminar el proceso remoto de esa conversación para retomarla

#### Scenario: El usuario rechaza terminar el proceso remoto
- **GIVEN** una sesión remota MUERTA cuyo proceso de Claude Code sigue ejecutándose en el host remoto
- **WHEN** el usuario la retoma y responde que no a la pregunta
- **THEN** el sistema muestra un mensaje que dice que la conversación sigue activa en el host
- **AND** no se lanza un segundo proceso, el proceso remoto sigue vivo y la sesión sigue MUERTA

#### Scenario: El usuario acepta terminar el proceso remoto
- **GIVEN** una sesión remota MUERTA cuyo proceso de Claude Code sigue ejecutándose en el host remoto
- **WHEN** el usuario la retoma y responde que sí a la pregunta
- **THEN** el proceso remoto anterior de esa conversación termina antes de lanzar el nuevo

#### Scenario: El proceso remoto no termina
- **GIVEN** el usuario aceptó terminar el proceso remoto de una conversación
- **WHEN** ese proceso sigue vivo tras el tiempo límite de terminación
- **THEN** el sistema muestra un error que lo dice, no lanza un segundo proceso y la sesión sigue MUERTA

#### Scenario: Terminar el proceso remoto sin preguntar
- **GIVEN** la opción `claude-manager-resume-stop-running` vale `t` y una sesión remota MUERTA cuyo proceso de Claude Code sigue ejecutándose en el host remoto
- **WHEN** el usuario la retoma
- **THEN** no se pregunta nada, el proceso remoto anterior termina y después se lanza el nuevo

#### Scenario: No terminar nunca el proceso remoto
- **GIVEN** la opción `claude-manager-resume-stop-running` vale `nil` y una sesión remota MUERTA cuyo proceso de Claude Code sigue ejecutándose en el host remoto
- **WHEN** el usuario la retoma
- **THEN** no se pregunta nada y el sistema muestra un mensaje que dice que la conversación sigue activa en el host
- **AND** no se lanza un segundo proceso, el proceso remoto sigue vivo y la sesión sigue MUERTA

### Requirement: Persistencia de sesiones remotas
El registro SHALL conservar entre reinicios de Emacs que una sesión es remota, con su host y su directorio, sin cambiar la versión del formato del registro.

#### Scenario: Reiniciar Emacs con una sesión remota
- **GIVEN** una sesión remota en `/ssh:mac:/Users/hector/proyecto` renombrada a "api"
- **WHEN** el usuario reinicia Emacs y abre el panel
- **THEN** la sesión aparece MUERTA con nombre "api"
- **AND** al retomarla se relanza en el host `mac`

#### Scenario: Abrir el panel sin conexión
- **GIVEN** un registro con sesiones remotas y el host remoto apagado
- **WHEN** el usuario abre el panel
- **THEN** el panel se abre sin esperar al host y muestra esas sesiones MUERTAS

### Requirement: Emacs no se bloquea con sesiones remotas
Recibir eventos de sesiones remotas, leer su título, calcular sus worktrees, redibujar el panel, crear, retomar y terminar sesiones remotas y desbloquear el llavero MUST NOT hacer I/O síncrona con el host remoto. Toda llamada al host MUST tener un tiempo límite explícito y, al agotarse o cancelarse, MUST terminar sus procesos locales.

#### Scenario: Host lento durante la lectura del título
- **GIVEN** una sesión remota cuyo host tarda varios segundos en responder
- **WHEN** Claude Code termina un turno y se lee su título
- **THEN** el usuario puede seguir editando en otro buffer sin pausas perceptibles

#### Scenario: Host lento durante el cálculo de worktrees
- **GIVEN** una sesión remota cuyo host tarda varios segundos en responder
- **WHEN** se calculan los worktrees de su repo
- **THEN** el usuario puede seguir editando en otro buffer sin pausas perceptibles

#### Scenario: Host lento al retomar
- **GIVEN** una sesión remota MUERTA cuyo host tarda varios segundos en responder al preflight
- **WHEN** el usuario la retoma
- **THEN** el comando vuelve al instante y el usuario puede seguir editando en otro buffer sin pausas perceptibles hasta que la sesión se lanza o falla

#### Scenario: Host lento al crear
- **GIVEN** un host que tarda varios segundos en responder
- **WHEN** el usuario crea una sesión en ese host
- **THEN** el comando vuelve al instante y el usuario puede seguir editando en otro buffer sin pausas perceptibles

#### Scenario: Esperar a que termine una sesión recién matada
- **GIVEN** una sesión remota que el usuario acaba de terminar y cuyo proceso aún sigue vivo en el host
- **WHEN** el usuario la retoma dentro del periodo de gracia
- **THEN** el sistema vuelve a comprobar el host con timers hasta que el proceso termina o se agota el periodo, sin bloquear Emacs

#### Scenario: Cancelar una operación remota
- **GIVEN** una operación remota en curso con un ssh vivo
- **WHEN** el usuario la cancela
- **THEN** el ssh y sus procesos hijos locales terminan

### Requirement: Worktrees de sesiones remotas
Los worktrees de una sesión remota SHALL calcularse en su host remoto, por SSH y sin abrir una conexión TRAMP, con las mismas reglas que los de una sesión local. El resultado MUST ser el mismo en hosts con herramientas GNU y en hosts BSD o macOS.

#### Scenario: Sesión en un host macOS
- **GIVEN** una sesión remota en un host macOS cuyo repo tiene dos worktrees en `.claude/worktrees/`
- **WHEN** se calculan sus worktrees
- **THEN** la fila muestra `2` seguido del tamaño total, sin abrir una conexión TRAMP

#### Scenario: Host inalcanzable
- **GIVEN** una sesión remota cuya fila muestra `1 80M` y cuyo host deja de responder
- **WHEN** se recalculan sus worktrees
- **THEN** la fila muestra `1 80M?` en un máximo de 30 segundos

### Requirement: Contraseña del llavero pedida al responder
Cuando una operación remota descubre que el llavero del host está bloqueado y no hay contraseña recordada, la operación SHALL pausarse en CONFIRMAR. La contraseña SHALL pedirse en el minibuffer con entrada oculta solo cuando el usuario responde sobre esa fila, y su verificación MUST NOT bloquear Emacs.

#### Scenario: Llavero bloqueado al retomar
- **GIVEN** una sesión remota MUERTA en un host macOS con el llavero bloqueado y sin contraseña recordada
- **WHEN** el usuario la retoma
- **THEN** la fila pasa a CONFIRMAR sin abrir el minibuffer
- **AND** al pulsar la tecla de retomar sobre la fila se pide la contraseña con entrada oculta y, si es correcta, la sesión se lanza

#### Scenario: Contraseña recordada
- **GIVEN** una contraseña del host recordada y vigente
- **WHEN** el usuario crea o retoma una sesión en ese host con el llavero bloqueado
- **THEN** la operación no se pausa y la sesión se lanza sin volver a pedirla

### Requirement: Retomar una sesión remota que sigue en segundo plano
Si en el host remoto la conversación de una sesión MUERTA está en una sesión en segundo plano de Claude Code, el sistema MUST NOT lanzar Claude Code sobre ella sin antes detenerla. Según la opción `claude-manager-resume-stop-running`, SHALL ofrecer detenerla (`ask`), detenerla sin preguntar (`t`) o no detenerla (`nil`). La comprobación no abre conexiones ssh adicionales cuando no hay sesión en segundo plano.

#### Scenario: La conversación está en segundo plano en el remoto
- **GIVEN** una sesión remota MUERTA cuya conversación está en una sesión en segundo plano de Claude Code con id corto `51fa75a2` en el host
- **WHEN** el usuario la retoma
- **THEN** el sistema pregunta si detener la sesión en segundo plano `51fa75a2` para retomarla aquí

#### Scenario: El usuario rechaza detener la sesión en segundo plano
- **GIVEN** una sesión remota MUERTA cuya conversación está en una sesión en segundo plano con id corto `51fa75a2` en el host
- **WHEN** el usuario la retoma y responde que no
- **THEN** el sistema muestra un mensaje que dice que la conversación sigue en segundo plano en el host y que se abre con `claude attach 51fa75a2`
- **AND** no se lanza Claude Code, la sesión en segundo plano sigue en marcha y la sesión sigue MUERTA

#### Scenario: El usuario acepta detener la sesión en segundo plano
- **GIVEN** una sesión remota MUERTA cuya conversación está en una sesión en segundo plano en el host
- **WHEN** el usuario la retoma y responde que sí
- **THEN** la sesión en segundo plano se detiene antes de lanzar Claude Code
- **AND** se abre una terminal con la misma conversación y la sesión pasa a ESPERA

#### Scenario: Detener la sesión en segundo plano remota sin preguntar
- **GIVEN** la opción `claude-manager-resume-stop-running` vale `t` y una sesión remota MUERTA cuya conversación está en una sesión en segundo plano en el host
- **WHEN** el usuario la retoma
- **THEN** no se pregunta nada, la sesión en segundo plano se detiene y después se abre una terminal con la misma conversación

#### Scenario: No detener nunca la sesión en segundo plano remota
- **GIVEN** la opción `claude-manager-resume-stop-running` vale `nil` y una sesión remota MUERTA cuya conversación está en una sesión en segundo plano con id corto `51fa75a2` en el host
- **WHEN** el usuario la retoma
- **THEN** no se pregunta nada y el sistema muestra el mensaje que dice que la conversación sigue en segundo plano en el host y que se abre con `claude attach 51fa75a2`
- **AND** no se lanza Claude Code, la sesión en segundo plano sigue en marcha y la sesión sigue MUERTA

#### Scenario: La sesión en segundo plano no se detiene
- **GIVEN** una sesión remota MUERTA cuya conversación está en una sesión en segundo plano que no se detiene en 10 segundos
- **WHEN** el usuario la retoma y acepta detenerla
- **THEN** el sistema muestra un mensaje que dice que no pudo detenerla
- **AND** no se lanza Claude Code y la sesión sigue MUERTA

#### Scenario: Otra conversación en segundo plano
- **GIVEN** una sesión remota MUERTA y, en el host, sesiones en segundo plano solo de otras conversaciones
- **WHEN** el usuario la retoma
- **THEN** no se pregunta nada y la sesión se retoma como siempre

#### Scenario: Claude Code no informa de sesiones en segundo plano
- **GIVEN** un host cuyo Claude Code no admite `claude agents --json` o cuya respuesta no se puede leer
- **WHEN** el usuario retoma una sesión remota MUERTA
- **THEN** la sesión se retoma como antes de este cambio, sin error por esa causa

### Requirement: Retomar la continuación de una conversación remota
Si Claude Code continuó la conversación de una sesión remota MUERTA en otra conversación, como hace `/background`, el sistema SHALL tratar esa continuación como la conversación de la sesión: comprueba si sigue en segundo plano y es la que se retoma. Si la continuación no tiene ningún turno, SHALL retomarse la conversación anterior. La comprobación MUST NOT abrir conexiones ssh adicionales.

#### Scenario: La continuación sigue en segundo plano
- **GIVEN** una sesión remota que el usuario pasó a segundo plano con `/background`, cuya continuación sigue en marcha en el host con id corto `e39f6161`
- **WHEN** el usuario la retoma
- **THEN** el sistema pregunta si detener la sesión en segundo plano `e39f6161` para retomarla aquí

#### Scenario: Retomar con lo hecho en segundo plano
- **GIVEN** una sesión remota pasada a segundo plano con `/background`, en cuya continuación hubo al menos un turno
- **WHEN** el usuario la retoma y acepta detener la sesión en segundo plano
- **THEN** se abre una terminal con la conversación entera, incluido lo hecho en segundo plano
- **AND** la fila conserva su nombre y sus tags, y las siguientes veces que se retome parte de esa conversación

#### Scenario: La continuación ya terminó
- **GIVEN** una sesión remota MUERTA cuya continuación tiene turnos y ya no está en segundo plano
- **WHEN** el usuario la retoma
- **THEN** no se pregunta nada y se abre una terminal con la continuación

#### Scenario: La continuación no tiene turnos
- **GIVEN** una sesión remota pasada a segundo plano con `/background`, sin ningún turno en la continuación
- **WHEN** el usuario la retoma y acepta detener la sesión en segundo plano
- **THEN** la sesión en segundo plano se detiene y se abre una terminal con la conversación anterior

#### Scenario: Primer turno mientras la pregunta está abierta
- **GIVEN** la pregunta para detener una continuación que no tenía turnos al empezar a retomar
- **WHEN** la continuación completa su primer turno y después el usuario responde que sí
- **THEN** se abre una terminal con la continuación, incluido ese turno

#### Scenario: El usuario siguió en la conversación anterior
- **GIVEN** una sesión remota MUERTA cuya conversación tiene turnos posteriores a su paso a segundo plano
- **WHEN** el usuario la retoma
- **THEN** se retoma esa conversación y no la continuación

#### Scenario: El usuario rechaza detener la continuación
- **GIVEN** una sesión remota MUERTA cuya continuación sigue en segundo plano en el host
- **WHEN** el usuario la retoma y responde que no
- **THEN** no se lanza Claude Code, la continuación sigue en marcha y la sesión sigue MUERTA
- **AND** si la vuelve a retomar, el sistema pregunta otra vez

#### Scenario: Transcript ilegible
- **GIVEN** una sesión remota MUERTA cuyo transcript no existe o no se puede leer
- **WHEN** el usuario la retoma
- **THEN** se retoma la conversación guardada, sin error por esa causa

#### Scenario: Una sola pregunta por la misma sesión en segundo plano
- **GIVEN** una sesión remota MUERTA cuya única conversación viva en el host es una sesión en segundo plano que corre como `claude --session-id ID`
- **WHEN** el usuario la retoma y acepta detenerla
- **THEN** no se pregunta además por un proceso activo de la conversación
