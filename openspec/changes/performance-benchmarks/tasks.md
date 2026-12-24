# Tasks

## 1. Comprobar que es viable en GitHub

- [x] 1.1 Confirmar con el autor si el parche puede publicarse en este repo, y anotar la respuesta en `design.md`. Si puede, añadirlo a `bench/` con su nota de origen; si no, ajustar la decisión 4 para usar Emacs PGTK sin parche.
- [x] 1.2 En una rama de prueba, compilar ese Emacs en GitHub Actions, guardarlo en caché, restaurarlo y abrir con él una ventana de 3840x2128 en `sway` sin pantalla. Verificar con una captura, y anotar en `design.md` el tiempo de compilación, el de restauración y el tamaño de la caché. Si compilar pasa de 30 minutos, parar y proponer el plan B.
- [x] 1.3 Con el banco mínimo, comparar `main` consigo mismo al menos 5 veces en CI. Anotar la dispersión de cada escenario y el margen elegido en `design.md`. Si el ruido no deja ver la pérdida de la agrupación, parar y revisar el diseño.

## 2. El banco en el repo

- [ ] 2.1 Añadir a `bench/` el programa falso, la carga del paquete desde un árbol dado y las mediciones de los escenarios (decisión 2). Verificar que cada escenario da CPU, lecturas y dibujos por segundo, y que al terminar no quedan procesos, también si se interrumpe.
- [ ] 2.2 Añadir la comparación alternada de dos árboles, con el descarte de rondas inválidas (decisiones 1 y 3). Verificar con tests, sin pantalla y con mediciones simuladas: la mediana y la dispersión, una ronda inválida que se repite, un banco roto que falla y un empeoramiento que se marca.
- [ ] 2.3 Añadir `bench/manifest.scm` y un objetivo del `Makefile` que compare el árbol actual con una referencia de git. Verificar en local que detecta la pérdida de la agrupación, con el intervalo por defecto puesto a `nil`, y que comparar un árbol consigo mismo no marca nada.
- [ ] 2.4 Añadir la búsqueda del commit con `git bisect run` (decisión 9), con un objetivo del `Makefile`, y la opción de `bench.py` para salir con error si hay regresión (decisión 7). Verificar con tests, en un repo temporal y con mediciones simuladas: encuentra el commit; ignora los que no tocan las fuentes; salta uno que no compila; usa el corte a la mitad; distingue culpable de sospechoso; y deja intactos el `HEAD` y los cambios de quien lo lanza. Verificar en local, con mediciones reales y una rama con la agrupación quitada en un commit intermedio, que señala ese commit.
- [ ] 2.5 Documentar en `README.md` cómo medir en local, cuánto tarda, cómo leer la tabla y cómo buscar una regresión. Verificar que los comandos documentados funcionan tal cual.

## 3. Integración en CI

- [ ] 3.1 Añadir `.github/workflows/bench.yml` (decisión 7): cron semanal y ejecución manual con base opcional, caché de Emacs, comparación con la última base buena, benchmarks de eventos y búsqueda del commit si hay regresión. Verificar en una rama de prueba: publica la tabla; termina sin medir si no cambian las fuentes; una regresión provocada hace fallar el job y el resumen nombra el commit; y un banco roto se distingue de una regresión. Verificar que no corre en pull requests. La elección de la base a partir del historial se prueba aparte, porque el cron solo corre desde `main`.
- [ ] 3.2 Explicar en `README.md`, en "Integración continua", cuándo corre, qué hacer si falla, cómo fijar la primera base o aceptar un empeoramiento, y cómo lanzarlo a mano antes de un paso a producción.
- [ ] 3.3 Ejecutar `nice -n 20 make compile`, `lint` y `test` dentro de `guix shell --pure -m manifest.scm` y verificar que pasan y que `test (31.1)` no cambia.
