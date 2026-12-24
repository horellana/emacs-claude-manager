# Tasks

## 1. Agrupar la salida en reposo

- [x] 1.1 Añadir `claude-manager-idle-output-interval` y fijar las latencias de eat en cada lectura según la última entrada (decisiones 1, 2 y 5), y corregir el comentario que explica las latencias a 0. Verificar con tests: en reposo una salida se muestra al vencer el intervalo y no antes; tras una tecla, un pegado o un clic se muestra al leerla, con lo pendiente delante; pasado un segundo se vuelve a agrupar; escribir en una sesión no afecta a otra; `nil` lo desactiva en una sesión ya abierta; los valores globales y las demás terminales eat no cambian. Revisar los tests existentes que exigen dibujo inmediato (`redisplay T1` a `T4`) según la spec nueva.
- [x] 1.2 Procesar en el acto las consultas de la terminal (decisión 3). Verificar con tests que se contesta sin esperar cada tipo de consulta que eat contesta, enteras y partidas en cualquier punto, y que la posición del cursor cuenta la salida pendiente.
- [x] 1.3 Verificar con tests que una salida con colores, movimientos, títulos y UTF-8, cortada en puntos aleatorios con semilla fija, deja el mismo texto, caras y títulos con y sin agrupación, y que la última salida aparece cuando el proceso termina en el acto.
- [x] 1.4 Documentar la opción en `README.md`, con el efecto visible y cómo desactivarla.

## 2. Temporizadores

- [x] 2.1 Cancelar los temporizadores de eat antes de su sentinel y al matar el buffer (decisión 4). Verificar con tests que no queda ninguno al terminar desde el panel, matar el buffer o salir el proceso, con y sin salida pendiente, y que no hay error si las variables internas no existen.

## 3. Comprobación final

- [x] 3.1 Ejecutar `nice -n 20 make compile`, `lint` y `test` dentro de `guix shell --pure -m manifest.scm` y verificar que pasan sin avisos.
- [x] 3.2 Repetir las mediciones del diseño con el código final, en un Emacs aparte sin sesiones de Claude y con la misma carga y tamaño: visible, oculto, cuatro sesiones y todo quieto, alternando el intervalo por defecto y `nil` en al menos 6 rondas. Anotar media, mínimo y máximo, y el eco de una tecla.
  - Resultado (2026-12-23): Emacs PGTK 31.1 parcheado, eat 0.9.4, `sway` sin pantalla a 3840x2128, programa falso a 20 fotogramas por segundo, 6 rondas alternadas de 2 o 2,5 s. % de un núcleo, media (mínimo-máximo):

    | Caso | `nil` | 0,2 s |
    |---|---|---|
    | 1 visible | 41,6 (37,7-43,7) | 12,9 (11,3-13,9) |
    | 1 oculta | 3,2 (3,1-3,5) | 3,1 (3,0-3,3) |
    | 4, 1 visible | 46,2 (43,4-49,0) | 22,8 (20,6-25,5) |
    | 1 visible, 5000 líneas | 49,8 (48,9-51,0) | 16,4 (11,1-20,1) |
    | 1 oculta, 5000 líneas | 25,3 (24,2-26,4) | 8,1 (7,6-8,8) |
    | 4 quietas, 1 visible | 0,0 (0,0-0,0) | 0,0 (0,0-0,1) |

    Eco de una tecla tras reposo, dos tandas de 8: 9,2 y 8,7 ms de media con `nil`; 9,7 y 12,0 ms con 0,2 s (máximo 18,6 ms). Medido antes de añadir la guarda para valores que no son números, que no cambia estos casos.
- [x] 3.3 Prueba manual con sesiones reales, una local y otra en `mac`: escribir mientras Claude trabaja, pegar, hacer clic, usar la rueda, cambiar el tamaño de la ventana, `C-g`, y ver que el estado, el título y el panel siguen funcionando. Repetir escribir y mirar en `emacs -nw`. Anotar el resultado y si los saltos de 0,2 s molestan.
  - Resultado (2026-12-23, Claude Code 2.1.355 en local y el de `mac`): **pasa** en Emacs gráfico y en `emacs -nw`. Mirando se agrupa (0,2 s); al teclear y pegar, el eco sale en el acto; después se vuelve a agrupar. La rueda, el clic, el cambio de tamaño, `C-g`, el estado, el título y el panel funcionan, y al terminar no queda ningún temporizador. Claude Code escribió entre 2 y 7 veces por segundo, no 20, así que con estas sesiones el ahorro es menor que el medido arriba. Las teclas se enviaron por programa: si los saltos de 0,2 s molestan a la vista lo tiene que juzgar el usuario.
