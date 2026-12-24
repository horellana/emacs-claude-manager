# Tasks

## 1. Comprobar que es viable en GitHub

- [x] 1.1 Confirmar con el autor si el parche puede publicarse en este repo, y anotar la respuesta en `design.md`. Si puede, añadirlo a `bench/` con su nota de origen; si no, ajustar la decisión 4 para usar Emacs PGTK sin parche.
- [x] 1.2 En una rama de prueba, compilar ese Emacs en GitHub Actions, guardarlo en caché, restaurarlo y abrir con él una ventana de 3840x2128 en `sway` sin pantalla. Verificar con una captura, y anotar en `design.md` el tiempo de compilación, el de restauración y el tamaño de la caché. Si compilar pasa de 30 minutos, parar y proponer el plan B.
- [ ] 1.3 Con el banco mínimo, comparar `main` consigo mismo al menos 5 veces en CI. Anotar la dispersión de cada escenario y el margen elegido en `design.md`. Si el ruido no deja ver la pérdida de la agrupación, parar y revisar el diseño.

## 2. El banco en el repo

- [ ] 2.1 Añadir a `bench/` el programa falso, la carga del paquete desde un árbol dado y las mediciones de los escenarios (decisión 2). Verificar que cada escenario da CPU, lecturas y dibujos por segundo, y que al terminar no quedan procesos, también si se interrumpe.
- [ ] 2.2 Añadir la comparación alternada de dos árboles, con el descarte de rondas inválidas (decisiones 1 y 3). Verificar con tests, sin pantalla y con mediciones simuladas: la mediana y la dispersión, una ronda inválida que se repite, un banco roto que falla y un empeoramiento que se marca.
- [ ] 2.3 Añadir `bench/manifest.scm` y un objetivo del `Makefile` que compare el árbol actual con una referencia de git. Verificar en local que detecta la pérdida de la agrupación, con el intervalo por defecto puesto a `nil`, y que comparar un árbol consigo mismo no marca nada.
- [ ] 2.4 Documentar en `README.md` cómo medir en local, cuánto tarda y cómo leer la tabla. Verificar que el comando documentado funciona tal cual.

## 3. Integración en CI

- [ ] 3.1 Añadir `.github/workflows/bench.yml` con la caché de Emacs, la comparación con la base y los benchmarks de eventos, para pull requests a `main`, push a `main` (solo la caché) y ejecución manual. Verificar que en un PR a `main` publica la tabla en el resumen, que no corre en un PR a `dev` y que un empeoramiento provocado aparece marcado sin fallar el job.
- [ ] 3.2 Explicar en `README.md`, en "Integración continua", cuándo corre, que es informativo y que se revisa antes de aprobar un PR a `main`.
- [ ] 3.3 Ejecutar `nice -n 20 make compile`, `lint` y `test` dentro de `guix shell --pure -m manifest.scm` y verificar que pasan y que `test (31.1)` no cambia.
