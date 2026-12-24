# Design

## Context

Emacs hace un redisplay tras cada lectura de un proceso. `fix-eat-redundant-redisplays` puso a 0 las latencias de eat por eso, y descartó subirlas porque "Emacs redibuja igual en cada lectura". Faltaba medir cuánto cuesta ese redisplay si el buffer no ha cambiado: muy poco.

Medido el 2026-12-23 con Emacs PGTK 31.1 (con el parche local de daños), eat 0.9.4, un sway sin pantalla a 3840x2128 y un programa falso que escribe un fotograma 20 veces por segundo. Las dos variantes se alternaron en el mismo proceso. % de un núcleo, media (mínimo-máximo):

| Caso | Latencias a 0 | Prototipo de este diseño | Rondas |
|---|---|---|---|
| 1 terminal visible | 40,4 (37,9-43,1) | 12,0 (10,6-13,4) | 6 de 3 s |
| 4 terminales, 1 visible | 45,6 (41,3-50,4) | 22,6 (21,7-23,6) | 6 de 3 s |
| 1 visible, 5000 líneas de historial | 41,0 (38,4-44,1) | 13,2 (12,1-14,2) | 5 de 2,5 s |
| 1 oculta, 5000 líneas de historial | 23,6 (21,3-24,6) | 7,5 (6,9-7,9) | 5 de 2,5 s |

El eco de una tecla tras reposo tardó 11 ms de media con las latencias a 0, 142 ms con 0,2 s fijos y 9 ms con el prototipo (5 teclas por caso).

Dos costes son de eat y ocurren en cada pasada: vuelve a poner propiedades de texto en todo el buffer, así que crece con el historial, y llama a `recenter`.

## Goals / Non-Goals

**Goals:**
- Menos pasadas de eat y menos redibujados cuando nadie escribe.
- El mismo eco que hoy al escribir.

**Non-Goals:**
- Abaratar cada pasada de eat (propiedades de texto, `recenter`). Corresponde a eat.
- Limitar el historial.
- Evitar que Emacs despierte en cada lectura.

## Decisions

1. **Cambiar las dos latencias de eat en cada lectura.** La función que ya filtra los argumentos del filtro del proceso (`claude-manager-host-eat--row-only-rewriter`) fija, en el buffer de la sesión, `eat-minimum-latency` y `eat-maximum-latency` antes de que eat las lea: 0 si hubo entrada hace menos de 1 s, si la agrupación está desactivada o si el texto trae una consulta; si no, el intervalo. Con latencia 0, eat procesa en el acto todo lo pendiente y en orden. No hace falta ningún temporizador para volver al reposo, porque se decide al leer. Alternativas descartadas:
   - Latencias fijas a 0,2 s: estropean el eco.
   - Una cola propia delante de eat: midió la misma CPU y obliga a mantener una segunda cola, su vaciado al terminar y su temporizador.
   - Dejar de leer el pty durante el intervalo: ahorra también los despertares, sobre todo en sesiones ocultas (11,7 % → 4,4 % con cuatro). Pero frenaría a Claude Code cuando escribe mucho, porque el pty se llena.
   - `process-adaptive-read-buffering`: su espera es demasiado corta para esta cadencia. No se midió.

2. **Detectar la entrada en el parámetro `input-function` de la terminal.** Las teclas, el pegado y los clics pasan por él. Se envuelve la función que pone `eat-exec`, y solo anota la hora. También pasan las respuestas a consultas y, si el programa lo pide, los movimientos del ratón sobre la ventana: abren un segundo de modo inmediato, que no molesta. Un programa que consultara la terminal más de una vez por segundo nunca se agruparía; en la prueba manual, Claude Code no lo hizo.

3. **Reconocer las consultas por su forma**, con la cola de la lectura anterior para las partidas. Son las que eat 0.9.4 contesta, salvo la de historial de su integración con el shell (OSC 51), que Claude Code no usa: DA (`c`), DSR (`n`), atributos de gráficos (`CSI ? … S`), colores (OSC 10 y 11 con `?`) y portapapeles (OSC 52 con `?`). Las que eat no contesta no se ven afectadas. Una coincidencia de más solo adelanta una actualización. Una consulta no reconocida tarda como mucho un intervalo.

4. **Cancelar los temporizadores de eat antes de su sentinel y en `kill-buffer-hook`.** Comprobado con eat 0.9.4: al terminar un proceso sin salida pendiente, el sentinel programa otro temporizador de corrección y cancela solo ese, así que el anterior queda vivo hasta una hora. Al matar el buffer con salida pendiente queda el de la cola. Con solo el hook del buffer sigue quedando el primero. Se cancelan también los dos temporizadores propios que ajustan el tamaño tras arrancar (0,3 y 2 s), si la sesión termina antes.

5. **Opción `claude-manager-idle-output-interval`**, un número de segundos o `nil`. Se consulta en cada lectura, así que vale para las sesiones abiertas. Un valor que no sea un número cuenta como `nil`: `setopt` solo avisa y, sin esa guarda, cada lectura fallaría y la pantalla quedaría congelada. El segundo de modo inmediato es una constante.

### Dependencias de eat

| Qué | Tipo | Si eat lo cambia |
|---|---|---|
| `eat-minimum-latency`, `eat-maximum-latency` | Opciones públicas | Sin ellas no se agrupa |
| Que se lean en cada llamada al filtro | Comportamiento, no documentado | El eco podría retrasarse; lo detecta un test |
| `eat-term-parameter` con `input-function` | API pública | No se detectaría la entrada; lo detecta un test |
| `eat--process-output-queue-timer`, `eat--shell-prompt-annotation-correction-timer` | Internas | Quedaría vivo un temporizador sin efecto, como hoy |

Las variables internas se leen solo si existen y contienen un temporizador, para que un cambio de nombre no dé error.

## Risks / Trade-offs

- [El texto de Claude avanza a saltos de 0,2 s mientras el usuario solo mira] → La opción permite acortar el intervalo o quitarlo. Se juzga en la prueba manual.
- [Si cambia el tamaño de la ventana con salida pendiente, eat redimensiona antes de procesarla] → Ya pasa con las latencias normales de eat, con menos margen. Claude Code redibuja al cambiar el tamaño. Se comprueba en la prueba manual.
- [Si un eat futuro contesta una consulta que no reconocemos, y el proceso termina con ella pendiente, eat intenta contestar a un proceso muerto y su sentinel falla, así que la sesión no se marcaría como terminada] → Con eat 0.9.4 solo puede pasar con la consulta de historial del shell (OSC 51), que Claude Code no usa. Al actualizar eat hay que revisar la lista.
- [Las mediciones usan un programa falso, no Claude Code] → La prueba manual incluye una sesión real. El ahorro medido no se extrapola.
- [El ruido entre rondas llega a 9 puntos] → Se compara alternando y con mínimo y máximo.

## Migration Plan

No hay datos que migrar. Las sesiones abiertas antes de actualizar siguen sin agrupar hasta que se retoman. Para volver atrás sin cambiar de versión, `claude-manager-idle-output-interval` a `nil`.
