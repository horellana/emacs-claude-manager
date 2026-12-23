# Tasks

## 1. Agrupar la salida en reposo

- [ ] 1.1 Añadir `claude-manager-idle-output-interval` y fijar las latencias de eat en cada lectura según la última entrada (decisiones 1, 2 y 5), y corregir el comentario que explica las latencias a 0. Verificar con tests: en reposo una salida se muestra al vencer el intervalo y no antes; tras una tecla, un pegado o un clic se muestra al leerla, con lo pendiente delante; pasado un segundo se vuelve a agrupar; escribir en una sesión no afecta a otra; `nil` lo desactiva en una sesión ya abierta; los valores globales y las demás terminales eat no cambian. Revisar los tests existentes que exigen dibujo inmediato (`redisplay T1` a `T4`) según la spec nueva.
- [ ] 1.2 Procesar en el acto las consultas de la terminal (decisión 3). Verificar con tests que se contesta sin esperar cada tipo de consulta que eat contesta, enteras y partidas en cualquier punto, y que la posición del cursor cuenta la salida pendiente.
- [ ] 1.3 Verificar con tests que una salida con colores, movimientos, títulos y UTF-8, cortada en puntos aleatorios con semilla fija, deja el mismo texto, caras y títulos con y sin agrupación, y que la última salida aparece cuando el proceso termina en el acto.
- [ ] 1.4 Documentar la opción en `README.md`, con el efecto visible y cómo desactivarla.

## 2. Temporizadores

- [ ] 2.1 Cancelar los temporizadores de eat antes de su sentinel y al matar el buffer (decisión 4). Verificar con tests que no queda ninguno al terminar desde el panel, matar el buffer o salir el proceso, con y sin salida pendiente, y que no hay error si las variables internas no existen.

## 3. Comprobación final

- [ ] 3.1 Ejecutar `nice -n 20 make compile`, `lint` y `test` dentro de `guix shell --pure -m manifest.scm` y verificar que pasan sin avisos.
- [ ] 3.2 Repetir las mediciones del diseño con el código final, en un Emacs aparte sin sesiones de Claude y con la misma carga y tamaño: visible, oculto, cuatro sesiones y todo quieto, alternando el intervalo por defecto y `nil` en al menos 6 rondas. Anotar media, mínimo y máximo, y el eco de una tecla.
- [ ] 3.3 Prueba manual con sesiones reales, una local y otra en `mac`: escribir mientras Claude trabaja, pegar, hacer clic, usar la rueda, cambiar el tamaño de la ventana, `C-g`, y ver que el estado, el título y el panel siguen funcionando. Repetir escribir y mirar en `emacs -nw`. Anotar el resultado y si los saltos de 0,2 s molestan.
