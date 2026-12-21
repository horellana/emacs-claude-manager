# event-channel Specification

## Purpose

Canal privado por el que las sesiones lanzadas desde Emacs, locales o remotas, envían sus eventos de hooks y piden datos a Emacs, sin que quien pueda conectarse a él pueda ejecutar código en Emacs.

## Requirements

### Requirement: El canal nunca ejecuta lo que recibe
Emacs SHALL recibir los eventos de las sesiones por un canal propio que solo interpreta mensajes de datos del protocolo de este sistema. Ningún contenido recibido por el canal MUST evaluarse como código ni producir otro efecto que los definidos para sus operaciones. El sistema MUST NOT exponer el servidor de Emacs a las sesiones.

#### Scenario: Un mensaje con código Lisp
- **GIVEN** un canal de eventos abierto
- **WHEN** un proceso envía por él `(kill-emacs)` u otra forma Lisp, sola o dentro de un campo de texto de un mensaje válido
- **THEN** Emacs sigue funcionando y no evalúa nada
- **AND** la conexión se cierra

#### Scenario: Una sesión no recibe la dirección del servidor de Emacs
- **WHEN** el usuario crea o retoma una sesión, local o remota
- **THEN** ni la configuración ni los argumentos de esa sesión contienen la dirección del servidor de Emacs
- **AND** sus eventos llegan al panel aunque el servidor de Emacs no esté arrancado

### Requirement: Formato de los mensajes
Cada petición SHALL ser una única línea con un objeto JSON terminada en salto de línea, de 16 KiB (16384 bytes, salto de línea incluido) como máximo, y una sola por conexión. El objeto MUST tener `v` igual a `1` y `op` igual a `event` o `password`, con exactamente los campos de esa operación. Un mensaje que no cumpla el formato MUST descartarse sin respuesta y sin cambiar ningún estado.

#### Scenario: Versión desconocida
- **WHEN** llega un mensaje de evento por lo demás válido con `v` igual a `2`
- **THEN** se descarta y ninguna sesión cambia de estado

#### Scenario: Campo desconocido en el sobre
- **WHEN** llega un mensaje de evento válido con un campo adicional al mismo nivel que `op`
- **THEN** se descarta y ninguna sesión cambia de estado

#### Scenario: Línea demasiado larga
- **WHEN** un proceso envía más de 16 KiB sin salto de línea
- **THEN** la conexión se cierra sin procesar nada

#### Scenario: JSON inválido o con anidamiento extremo
- **WHEN** llega una línea que no es JSON válido, o un JSON con miles de niveles de anidamiento
- **THEN** se descarta y Emacs sigue funcionando

#### Scenario: Mensaje fragmentado
- **WHEN** un mensaje válido llega partido en varios trozos dentro del plazo
- **THEN** se procesa igual que si hubiera llegado entero

### Requirement: Operación de evento
Un mensaje `event` SHALL llevar `emacs_id`, el identificador UUID de la sesión en Emacs, y `event`, un objeto con al menos `hook_event_name` (uno de los eventos que el sistema registra) y `session_id` (un UUID). Los campos opcionales del evento SHALL ser textos de largo acotado; los campos que el sistema no conoce dentro de `event` MUST ignorarse. Un evento válido SHALL producir el mismo efecto en la sesión que hoy y no tiene respuesta.

#### Scenario: Evento válido
- **GIVEN** una sesión viva en TRABAJANDO
- **WHEN** llega por el canal un evento `Stop` con su `emacs_id` y un `session_id` UUID
- **THEN** en a lo sumo 1 segundo la sesión pasa a TERMINÓ

#### Scenario: Campo extra dentro del evento
- **WHEN** llega un evento válido cuyo objeto `event` trae un campo que el sistema no conoce
- **THEN** el evento se aplica y el campo extra se ignora

#### Scenario: Identificador de conversación inválido
- **GIVEN** una sesión viva con su conversación de Claude Code conocida
- **WHEN** llega un evento suyo cuyo `session_id` no es un UUID
- **THEN** el evento se descarta y la conversación que retomaría `R` no cambia

#### Scenario: Evento de una sesión desconocida
- **WHEN** llega un evento válido cuyo `emacs_id` no corresponde a ninguna sesión registrada
- **THEN** se descarta y ninguna sesión cambia de estado

#### Scenario: Nombre de evento desconocido
- **WHEN** llega un evento cuyo `hook_event_name` no es uno de los que el sistema registra
- **THEN** se descarta y la sesión no cambia de estado

### Requirement: Operación de contraseña
Un mensaje `password` SHALL llevar `nonce`, 8 caracteres hexadecimales. Si el nonce está registrado y no se ha usado, Emacs SHALL responder una línea JSON con la contraseña asociada en `password` (o `null` si no hay) y olvidarlo. Un nonce desconocido, caducado o ya usado SHALL responderse con `password` en `null`. La contraseña MUST NOT entregarse más de una vez.

#### Scenario: Primera petición de un nonce
- **GIVEN** un lanzamiento remoto que registró un nonce con una contraseña
- **WHEN** el host pide la contraseña con ese nonce
- **THEN** recibe la contraseña una vez

#### Scenario: Segunda petición del mismo nonce
- **GIVEN** un nonce cuya contraseña ya se entregó
- **WHEN** cualquier proceso vuelve a pedirla con ese nonce
- **THEN** la respuesta lleva `password` en `null`

### Requirement: Límites del canal
El canal SHALL cerrar una conexión que no complete su línea en 5 segundos y SHALL aceptar como máximo 32 conexiones abiertas a la vez, cerrando las que excedan el tope. Recibir un mensaje MUST limitarse a acumular y encolar; su efecto SHALL aplicarse de forma diferida, sin bloquear a Emacs ni al proceso que envía.

#### Scenario: Conexión que no termina su línea
- **WHEN** un proceso abre una conexión y envía medio mensaje sin completarlo
- **THEN** a los 5 segundos la conexión se cierra y el canal sigue aceptando mensajes

#### Scenario: Muchas conexiones a la vez
- **GIVEN** 32 conexiones abiertas que no envían nada
- **WHEN** se abre otra conexión
- **THEN** esa conexión se cierra
- **AND** Emacs sigue respondiendo al usuario sin pausas perceptibles

#### Scenario: Ráfaga de eventos válidos
- **GIVEN** cuatro sesiones en TRABAJANDO que envían eventos continuamente
- **WHEN** el usuario edita un archivo en otro buffer
- **THEN** la edición responde sin pausas perceptibles y cada sesión refleja su último estado

### Requirement: Socket local privado
El canal local SHALL ser un socket Unix en un directorio privado del usuario, propio de cada instancia de Emacs, abierto al lanzar o retomar la primera sesión y cerrado al salir de Emacs. El directorio MUST tener permisos 0700 y pertenecer al usuario, y el socket 0600; si el directorio no cumple, el sistema MUST negarse a lanzar con un error que lo nombre.

#### Scenario: Otro usuario de la máquina local
- **GIVEN** un canal de eventos abierto
- **WHEN** otro usuario de la máquina intenta conectarse a él
- **THEN** el sistema operativo le niega el acceso

#### Scenario: Directorio ajeno
- **GIVEN** que el directorio del canal existe y pertenece a otro usuario o tiene permisos más abiertos que 0700
- **WHEN** el usuario crea una sesión
- **THEN** el sistema muestra un error que nombra ese directorio y no lanza nada

#### Scenario: Dos instancias de Emacs
- **GIVEN** dos Emacs del mismo usuario, cada uno con sesiones vivas
- **WHEN** las sesiones de ambos generan eventos
- **THEN** cada evento llega solo al Emacs que lanzó su sesión

#### Scenario: Restos de un Emacs que terminó mal
- **GIVEN** un socket abandonado en el directorio del canal por un Emacs que ya no existe
- **WHEN** el usuario crea una sesión en otro Emacs
- **THEN** el socket abandonado se borra y la sesión se lanza con normalidad

#### Scenario: Salir de Emacs
- **GIVEN** un canal de eventos abierto
- **WHEN** el usuario sale de Emacs
- **THEN** el socket del canal desaparece
