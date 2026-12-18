# Tasks

Requisito previo: `speed-up-ci-tests` fusionado en `dev` (planificador inyectable, cola de timers falsa y tiempos en `defvar`). La rama de implementación sale de ese `dev`.

## 1. Línea base

- [x] 1.1 Medir cuánto bloquea hoy cada operación y guardarlo en `openspec/changes/non-blocking-session-ops/baseline.md`. Operaciones: crear remoto, retomar remoto (sin nada vivo, con segundo plano, con huérfano y dentro del periodo de gracia), verificar contraseña, retomar local (con y sin segundo plano) y leer un transcript local de 2 MiB. Carga: stubs de ssh y `claude` de los tests con retrasos de 0, 2 y 5 s. Método: el tiempo que tarda en volver la llamada al comando (lo que el usuario espera sin poder escribir; un timer real no sirve porque corre durante `accept-process-output` y `sleep-for`), 5 repeticiones, mediana y peor caso, con la máquina y la versión de Emacs. Se verifica con la tabla en `baseline.md`.

## 2. Núcleo de operaciones (slice 1)

- [x] 2.1 Añadir la tabla de operaciones por sesión (tipo, paso visible, proceso, timer, continuación, CALLBACK, error) y la comprobación de "operación actual" de cada paso (D1, D2). Las comprobaciones de timer pendiente usan `claude-manager-timer-pending-p`, nunca `timer-list`. Se verifica con tests unitarios: una operación nueva sobre una sesión con operación se rechaza con un mensaje, y un callback de una operación cancelada no hace nada.
- [x] 2.2 Mostrar en el panel el paso de la operación en lugar del estado, con el error en el tooltip, y ordenar CONFIRMAR junto a NECESITA-PERMISO. Se verifica con tests del panel para cada paso y para el orden (escenario "Una operación espera confirmación").
- [x] 2.3 Añadir el helper `claude-manager-test-await` sobre `claude-manager-test-advance-clock` y `claude-manager-test-settle`, con tope de pasos (D8). Se verifica con un test del helper: una operación de 10 s de timers falsos termina en menos de 0,1 s reales, y una que nunca llama al CALLBACK falla por el tope y no se cuelga.
- [x] 2.4 Implementar la pausa CONFIRMAR: guardar la continuación, avisar con `message`, `claude-manager-core--confirm-timeout` y la caducidad (D3). Se verifica con tests de los escenarios "La pausa caduca" y "La opción decide sin preguntar", y de que no se abre el minibuffer al pausar.
- [x] 2.5 `R` sobre una fila en CONFIRMAR hace la pregunta y reanuda; `k` sobre una fila con operación la cancela y mata sus procesos (D4). Se verifica con tests de los escenarios "El usuario confirma", "El usuario rechaza" (mismo texto que hoy), "Retomar dos veces" y "Cancelar una operación en curso", y de que tras cancelar no queda ningún proceso `claude-manager-*` vivo.
- [x] 2.6 Hacer asíncrono `claude-manager-remote--preflight` sobre `--run-async`, con los mismos errores por callback (D6). Se verifica con los tests del preflight migrados a la forma asíncrona y con el escenario "El host no responde al retomar".
- [x] 2.7 Documentar en el README los pasos visibles, la pausa CONFIRMAR y el uso de `R` y `k` sobre filas con operación. Se verifica revisando el diff.

## 3. Operaciones remotas (slice 2)

- [x] 3.1 Crear en remoto de forma asíncrona, con la fila provisional en INICIANDO que solo se guarda al lanzar y desaparece con un error (D2). Se verifica con tests de "Creación correcta", "La creación falla", "Host lento al crear" y "Contraseña incorrecta" (no queda ninguna fila).
- [x] 3.2 Hacer asíncrona la verificación del llavero y pedir la contraseña al responder la pausa. Se verifica con tests de "Llavero bloqueado al retomar" y "Contraseña recordada", y de que la contraseña no aparece en el argv de ningún proceso.
- [x] 3.3 Hacer asíncronos `--stop-remote-background` y `--end-orphan`, cada uno tras su pausa, en el orden actual (primero el segundo plano). Se verifica con los tests de `resume-background-session` y del huérfano migrados, incluidos "No se detiene a tiempo" y "El proceso remoto no termina", sin esperas reales.
- [x] 3.4 Reescribir `--await-remote-end` con timers sobre el planificador y pasar `killed-at` a `claude-manager-now` en el mismo commit (D7). Se verifica con un test en reloj falso del escenario "Esperar a que termine una sesión recién matada": vuelve a comprobar cada 1 s y se rinde al acabar la gracia.
- [x] 3.5 Añadir el test de "Emacs sigue respondiendo" en remoto (D8): con un stub de ssh que tarda 1 s en responder al preflight, la llamada a retomar vuelve en menos de 50 ms y la operación termina después por el CALLBACK. Se verifica con ese test en verde y viendo que falla contra el código síncrono.

## 4. Operaciones locales (slice 3)

- [x] 4.1 Hacer asíncronos `claude agents --json` y `claude stop` al retomar en local, con polling por timers y sin superponer consultas (D7). Se verifica con tests en reloj falso: se rinde a los `--background-stop-wait` s, y una consulta colgada se mata al agotar su tope.
- [x] 4.2 Añadir el test de "Emacs sigue respondiendo" en local (escenario "Retomar una sesión con `claude` lento"): con un `claude` que tarda 1 s, la llamada vuelve en menos de 50 ms y la operación termina después por el CALLBACK. Se verifica con ese test en verde y viendo que falla contra el código síncrono.

## 5. Limpieza (slice 4)

- [x] 5.1 Migrar las llamadas de los tests a `claude-manager-create` y `claude-manager-resume` al helper `claude-manager-test-await`, con un script. Se verifica con `grep` (ninguna llamada usa ya el valor de retorno como sesión lanzada) y con la suite en verde.
- [x] 5.2 Eliminar `claude-manager-remote--run` y `claude-manager-core--run-claude`, y quitar la excepción de timers reales de `claude-manager-remote-core-test-with`. Se verifica con la suite en verde sobre timers falsos, con `grep` (ni `remote--run ` ni `run-claude` ni `sleep-for` ni `accept-process-output` fuera de los tests), con `make compile` sin avisos y con la suite en verde.
- [x] 5.3 Repetir la medición de la tarea 1 y añadir la tabla antes/después a `baseline.md`. Se verifica con que la llamada vuelve en menos de 50 ms en todas las operaciones.
- [x] 5.4 Prueba manual en `mac`, retomando una sesión remota: con el llavero bloqueado, con una sesión en segundo plano y con un huérfano. En cada caso comprobar que se puede editar en otro buffer, que la fila pasa por RETOMANDO y CONFIRMAR, y que `k` cancela sin dejar ssh vivos. Fijar `claude-manager-core--confirm-timeout`. Se verifica anotando el resultado en esta tarea.
  - Resultado parcial (2026-12-18, 57e8224): Emacs sin ventana con el código de la rama, registro y servidor propios, manejado con `emacsclient`, contra `mac` (Darwin arm64). La edición en otro buffer se comprobó con el tiempo de vuelta de cada llamada.
    - Huérfano (proceso falso con `--session-id ID` en su propio grupo): `resume` volvió en 2–3 ms; la fila pasó por RETOMANDO y CONFIRMAR con «La conversación sigue activa en mac. ¿Terminarla y retomarla aquí?». `k` terminó `declined` con «La conversación sigue activa en mac», sin tocar el proceso y sin ssh vivos. `R` y sí: DETENIENDO, el huérfano terminó y la sesión se relanzó (`ok`).
    - Segundo plano (`claude --bg` real): pausa con «La conversación sigue en segundo plano (4ceac595) en mac. ¿Detenerla y retomarla aquí?». `k` terminó `declined` con el texto de `claude attach` y la sesión siguió en segundo plano. `R` y sí: DETENIENDO, `claude stop` la detuvo y la conversación siguió como sesión interactiva en Emacs (`ok`, 0.9 s tras `R`).
    - `k` durante RETOMANDO: `cancelled` con «Operación cancelada» y sin procesos ssh vivos.
    - Además, `CLAUDE_MANAGER_TEST_SSH_HOST=mac`: el test contra el host real pasó (2 de 2).
    - `claude-manager-core--confirm-timeout` queda en 300 s (decisión del usuario).
    - Llavero bloqueado: el usuario lo da por aceptado sin prueba manual (2026-12-18); lo cubren los tests automáticos de la pausa del llavero (`R` con contraseña, `k` con «No se desbloqueó el llavero de HOST»).
