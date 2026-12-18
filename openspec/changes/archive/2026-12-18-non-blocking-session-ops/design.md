# Design

## Context

Ver proposal.md (Why). Estado actual en `dev` (5ef2076):

- Toda llamada síncrona a ssh pasa por `claude-manager-remote--run`, que envuelve `--run-async` con un bucle de `accept-process-output`. Tiene cuatro llamadores: `--preflight` (tope 10 s), `--verify-password` (10 s), `core--end-orphan` (15 s) y `core--stop-remote-background` (15 s).
- `core--await-remote-end` repite el preflight con `sleep-for 1` durante el periodo de gracia del kill (12 s).
- `core--run-claude` ejecuta `claude agents --json` y `claude stop` con `accept-process-output` (tope 5 s). `--stop-local-background` hace polling con `sleep-for 0.5` hasta 10 s.
- `password-read` (`core--keychain-password`) y `y-or-n-p` (`core--confirm-stop`) se llaman a mitad de la cadena, después del preflight.
- Peor caso estimado sumando los topes del código, sin medir: ~60-70 s congelado al retomar en remoto y ~20 s al retomar en local, sin contar el tiempo de las preguntas. La tarea 1 lo mide de verdad.
- Ya son asíncronos y no se tocan: la lectura remota del título, los worktrees, la lectura del directorio (`non-essential`) y el registro (E/S local pequeña).

Dependencia: `speed-up-ci-tests` se fusiona antes y aporta un planificador inyectable (`claude-manager-run-at-time-function` con el envoltorio `claude-manager-run-at` y su cancelación), una cola de timers falsa que avanza con `claude-manager-test-with-clock`, y los tiempos de `core` y `remote` como `defvar`. Ese change deja `killed-at` con `float-time` y los dos bucles con `sleep-for` tal cual, para que este change los reescriba.

## Goals / Non-Goals

**Goals:**
- Ningún comando de sesión espera a un proceso externo ni duerme en el hilo de Emacs.
- Toda espera tiene un plazo explícito y es cancelable, y al cancelarse no deja procesos locales vivos.
- Los tests de las operaciones corren sin esperas reales.

**Non-Goals:**
- Cambiar los topes de tiempo, los scripts remotos o el formato del registro.
- Hacer asíncrona la E/S local del registro o del transcript local, salvo que la medición de la tarea 1 lo justifique (más de 50 ms).
- Mostrar progreso fino (porcentajes): basta con la operación en curso en la fila.

## Decisions

### D1. Callbacks más un registro de operación por sesión

Cada operación es una cadena de pasos con callbacks, como el `--run-async` actual. Su estado vive en un registro de operación por sesión: tipo (`create`, `resume`, `kill`), paso visible (INICIANDO, RETOMANDO, DETENIENDO, CONFIRMAR), proceso y timer vivos, continuación pendiente si está pausada, y CALLBACK del llamador. Cada paso comprueba que la operación sigue siendo la actual antes de actuar, así que un callback tardío de una operación cancelada no hace nada.

Alternativas descartadas:
- **Threads de Emacs:** son cooperativos, un `user-error` en un thread no llega al usuario y `read-passwd` fuera del hilo principal es frágil.
- **Una librería de promesas o `aio`:** añade una dependencia para cuatro cadenas cortas.
- **Una abstracción general de tareas encadenables:** no hay una segunda implementación que la justifique; el registro de operación cubre lo necesario.

### D2. La operación es transitoria y no es un estado

El paso visible se guarda fuera de `claude-manager-session-state`, en una tabla de operaciones por id de sesión, y nunca se escribe en el registro. La máquina de estados (`claude-manager-state.el`) no cambia. El panel muestra el paso de la operación en lugar del estado cuando hay una. Si Emacs se cierra a mitad de camino, la sesión sigue MUERTA en el registro y se puede retomar.

Al crear, la sesión se registra en memoria al instante con su operación para que el panel la muestre, pero el guardado en el registro se hace solo al lanzar Claude Code. Si la creación falla, se quita de memoria. El escenario existente "Contraseña incorrecta: no aparece ninguna fila nueva" de `remote-sessions` se interpreta como "no queda ninguna fila nueva": la fila provisional existe mientras dura la operación y desaparece con el error.

### D3. Las decisiones a mitad de camino pausan la operación

Cuando el preflight o `claude agents` revelan una sesión en segundo plano, un huérfano o el llavero bloqueado sin contraseña recordada, la operación guarda su continuación, pasa a CONFIRMAR y avisa con `message` (qué se pide y "pulsa R para responder, k para cancelar"). `R` sobre esa fila hace la pregunta (`y-or-n-p` o `password-read`) desde el comando, es decir, por una acción del usuario, y reanuda la continuación. `k` cancela con el mismo mensaje de rechazo de hoy (D11). Una pausa caduca a los `claude-manager-core--confirm-timeout` segundos y entonces se cancela.

Con `claude-manager-resume-stop-running` en `t` o `nil` no hay pausa: se decide sin preguntar, como hoy. Si hay segundo plano y huérfano a la vez, son dos pausas sucesivas, en el mismo orden que hoy (primero el segundo plano).

Al confirmar no se repite el preflight: el script de parada y el de `end-orphan` comprueban el estado por sí mismos.

Alternativas descartadas:
- **Preguntar en el minibuffer cuando llega el resultado:** quita el foco mientras el usuario escribe en otro buffer.
- **Mezcla según la latencia:** dos caminos de UI para lo mismo y más casos de test.

### D4. Una operación por sesión y cancelación con `k`

Antes de empezar, una operación comprueba la tabla. Si ya hay una para esa sesión, la nueva petición se rechaza con `message`. La excepción es `R` sobre una fila en CONFIRMAR, que responde a la pausa. `k` sobre una fila con operación la cancela: cancela su timer, mata el grupo de procesos del ssh o `claude` en curso con `claude-manager-remote--kill-group` y llama al CALLBACK con `cancelled`. `C-g` deja de servir porque ya no hay espera en el hilo de Emacs.

### D5. API pública

```elisp
(claude-manager-create DIR &optional CALLBACK)  ; => la sesión provisional
(claude-manager-resume ID &optional CALLBACK)   ; => la sesión
(claude-manager-kill   ID &optional CALLBACK)
;; CALLBACK: (lambda (status session err))
;; status: ok | error | cancelled | declined; err: texto del error o nil
```

Las funciones vuelven al instante. Los errores detectables antes de empezar (sesión desconocida, no está MUERTA, sin conversación, directorio local inexistente, ruta remota inválida, operación ya en curso) siguen siendo `user-error` síncronos. Así se conservan los tests que los esperan.

`claude-manager-kill` sobre una sesión viva sin operación sigue siendo inmediato (el kill de la terminal no espera) y llama al CALLBACK al instante. Su papel nuevo es cancelar una operación en curso.

Esto rompe la API: quien usaba el valor de retorno como sesión ya lanzada debe pasar un CALLBACK. Los únicos consumidores son los tests del paquete.

### D6. Errores tardíos

Un error que hoy es `user-error` a mitad de camino se convierte en `(error TEXTO)` de la operación. Se muestra con `(message "%s" TEXTO)`, va al CALLBACK y se guarda en el tooltip de la fila hasta la siguiente operación sobre ella. Los textos no cambian: son contrato de tests y docs.

### D7. Esperas con timers en vez de `sleep-for`

- `await-remote-end`: un timer re-arma el preflight asíncrono cada 1 s mientras siga el huérfano y no se acabe la gracia. En el mismo cambio, `killed-at` pasa de `float-time` a `claude-manager-now`, para que la gracia y el plazo usen el reloj inyectado.
- `--stop-local-background`: `claude stop` asíncrono y después `claude agents` asíncrono re-armado con un timer cada `--background-poll` s hasta `--background-stop-wait`. Un `claude agents` en vuelo nunca se superpone con el siguiente.
- Todos los timers pasan por `claude-manager-run-at` (un solo disparo; no hace falta REPEAT).
- Para saber si un timer sigue programado se usa `claude-manager-timer-pending-p` (de `speed-up-ci-tests`), nunca `timer-list`: un timer falso no está en `timer-list`.

### D8. Tests sin esperas reales

Un helper `claude-manager-test-await (FORM)` ejecuta la operación con un CALLBACK que guarda el resultado y avanza la cola de timers falsa hasta que llega, con un tope de pasos. Se construye sobre los helpers de `speed-up-ci-tests`: `claude-manager-test-advance-clock` para mover el reloj y disparar en orden los timers vencidos, y `claude-manager-test-settle` para la ronda de timers ya vencidos. No define su propia forma de avanzar la cola. Las ~182 llamadas a `claude-manager-create` y `claude-manager-resume` cambian solo en la llamada, no en sus aserciones. Para los procesos reales (stubs de ssh y `claude`), el helper bombea `accept-process-output` con un tope corto, como los tests de `--run-async`.

`claude-manager-remote-core-test-with` corre hoy sobre timers reales, porque el `remote--run` síncrono esperaría para siempre un timeout falso. Esa excepción se quita en el slice 4, junto con `remote--run`.

Un test de "Emacs sigue respondiendo" retoma una sesión cuyo stub tarda 1 s y comprueba que la llamada vuelve en menos de 50 ms y que la operación termina después, por el CALLBACK. No sirve comprobar que un timer real se dispara durante la operación: Emacs ejecuta timers dentro de `accept-process-output` y de `sleep-for` (comprobado en Emacs 31.1), así que ese test también pasaría con el código síncrono, que no lee el teclado mientras espera. Lo que bloquea al usuario es el tiempo que el comando tarda en devolver el control al bucle de comandos, y eso es lo que se mide.

### D9. Specs

"Emacs no se bloquea" de `session-panel` pasa a cubrir las acciones del usuario. "Emacs no se bloquea con sesiones remotas" de `remote-sessions` cubre crear, retomar, terminar y el llavero. Los requisitos nuevos son ADDED, para no chocar con los MODIFIED de `resume-background-session`. Las preguntas de ese change ("se pregunta al usuario…") siguen siendo válidas: ahora se hacen al responder la pausa.

### D10. Orden de trabajo

Un solo change en 4 slices secuenciales, porque comparten `core.el` y el contrato de la API:

1. **Núcleo:** tabla de operaciones, indicador en el panel y orden por atención, pausa y caducidad, `R` y `k`, `--preflight` asíncrono y el helper de tests.
2. **Remoto:** crear y retomar con llavero, segundo plano y huérfano asíncronos, `await-remote-end` con timers y `killed-at` con el reloj inyectado.
3. **Local:** retomar con `claude agents` y `claude stop` asíncronos.
4. **Limpieza:** se eliminan `claude-manager-remote--run` y `core--run-claude`, y se migran las llamadas de los tests.

Antes del slice 1 se mide cuánto bloquea hoy cada operación (tarea 1), para tener línea base y validar después.

### D11. Detalles fijados con el plan de tests

Respuestas a las preguntas abiertas del plan de tests, aprobadas por el usuario el 2026-12-16:

1. **Nombres internos.**
   - El paso visible se lee con `claude-manager-operation-step` (ID) y se escribe con `claude-manager-operation-set-step` (ID STEP), en `claude-manager-model.el`. Los pasos son `starting`, `resuming`, `stopping` y `confirm`, o nil.
   - `claude-manager-remote--preflight` y `claude-manager-remote--verify-password` pasan a ser asíncronos con un CALLBACK como último argumento: `(PLIST ERR)` y `(OK)`.
   - Un id inválido o un host con un nombre no válido siguen siendo `user-error` síncronos.
2. **`k` sobre una fila con operación no pide confirmación.** Cancelar no pierde nada. La confirmación de "Terminar y olvidar sesiones" sigue aplicándose a las sesiones vivas.
3. **Finales que no son éxito:**

   | Final | Estado del CALLBACK | Mensaje |
   |---|---|---|
   | `R` y la respuesta es no | `declined` | el texto de rechazo de hoy |
   | opción `nil` | `declined` | el texto de rechazo de hoy |
   | `k` sobre CONFIRMAR | `declined` | el texto de rechazo de hoy |
   | `k` a mitad de un paso | `cancelled` | "Operación cancelada" |
   | caducidad | `cancelled` | "La confirmación caducó; no se retomó la sesión" |

   El CALLBACK propio de `claude-manager-kill` cuando cancela una operación recibe `ok`.
4. **La pregunta sobre una pausa.** `R` cancela el timer de caducidad antes de preguntar. Un `C-g` en la pregunta deja la operación en pausa, con una caducidad nueva, para poder responder otra vez.
5. **Fallos locales inmediatos siguen siendo síncronos.** Faltan `jq`, `emacsclient` o `timeout`, o el backend no arranca ("Cannot start claude"). `claude-manager-create` en local no espera nada y llama al CALLBACK antes de volver.
6. **DETENIENDO** es el paso de un resume mientras se detiene la sesión en segundo plano o se termina el huérfano, tras confirmar. `claude-manager-kill` sobre una sesión viva sigue siendo inmediato.
7. **`x`, `r` y `t` sobre una fila con operación se rechazan** con el mensaje de operación en curso, porque olvidar o guardar una fila provisional rompería D2. `RET` se comporta como hoy.
8. **Textos nuevos, exactos:**
   - Rechazo: "Ya hay una operación en curso en esta sesión".
   - Pausa: "«NOMBRE»: PREGUNTA Pulsa R en el panel para responder o k para cancelar.". NOMBRE es el nombre efectivo de la sesión y PREGUNTA el texto de la pregunta que se hará.
   - Cancelación y caducidad: los de la tabla del punto 3.
   - `k` sobre la pausa del llavero: `declined` con "No se desbloqueó el llavero de HOST" (HOST es el host remoto). Esa pausa no tenía texto de rechazo previo; aprobado por el usuario el 2026-12-18.

Los stubs de test ganan una opción de retraso (`test/bin/ssh-stub` y `claude-agents-stub`), y cada test existente se migra en el slice cuyo cambio lo rompe: cada slice deja la suite en verde.

## Risks / Trade-offs

- [Un callback tardío actúa sobre una operación ya cancelada o sustituida] → Cada paso comprueba que su operación sigue siendo la actual (D1). Hay tests de cancelación a mitad de cada paso.
- [La pausa pasa desapercibida y la sesión se queda sin retomar] → El `message` al pausar, la fila arriba del panel y la caducidad, que la devuelve a MUERTA.
- [Migrar ~182 llamadas en los tests introduce errores] → El helper `claude-manager-test-await` limita el cambio a la llamada. El slice 4 lo hace con un script y revisa el diff.
- [La fila provisional al crear contradice la letra de "no aparece ninguna fila nueva"] → Se documenta la interpretación (D2) y hay un test de que la fila desaparece con el error.
- [Matar el ssh local no termina el proceso remoto al instante] → Ya pasa hoy. El vigilante remoto lo termina en segundos y `await-remote-end` lo espera al retomar.

## Migration Plan

Sin migración de datos: el registro no cambia. El rollback es revertir el merge. Una operación interrumpida no deja nada persistido (D2).

## Open Questions

- Valor por defecto de `claude-manager-core--confirm-timeout`: resuelto, 300 s (5 minutos), confirmado por el usuario el 2026-12-18 tras la prueba manual.
