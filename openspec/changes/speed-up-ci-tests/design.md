# Design

## Context

Ver proposal.md (Why) para la medición. Estado actual relevante:

- El paquete ya tiene un reloj inyectable: `claude-manager-clock-function` (por defecto `#'float-time`) leído por `claude-manager-now` en `claude-manager-model.el`, y el helper de tests `claude-manager-test-with-clock` / `claude-manager-test-set-clock` / `claude-manager-test-run-timers`. Lo usan el modelo y el panel, pero no `core` ni `remote`.
- Hay dos tipos de espera con deadline en `core` y `remote`:
  1. **Polling de una consulta** (`core--stop-local-background`, core.el:427; `core--await-remote-end`, core.el:519): el bucle consulta, mira `float-time` y duerme con `sleep-for`. El "proceso" que observa es una consulta que el test ya controla con stubs.
  2. **Espera a un proceso vivo** (`core--local-agents`, core.el:392; `remote--run`, remote.el:137): `accept-process-output` contra un proceso real hasta un deadline, y luego lo mata.
- Los scripts de shell generados (`core--stop-background-script`, el limpiador del host remoto de core.el:258, `end-orphan`) llevan los tiempos como números literales y corren bajo `dash` y `bash` reales con el `timeout` de coreutils.
- Los timeouts son `defconst`. Varios tests ya los rebajan con `let` (core-test.el:1372 fija `background-stop-wait` en 1), así que dinámicamente ya se comportan como variables especiales.
- Varios archivos de test hacen `require` de otros archivos de test (`remote-ssh` → `remote-core` → `core-test`), así que, al correr un archivo, ERT ejecuta también los tests cargados. En una prueba local con 4 procesos se ejecutaron 1264 tests en lugar de 668, y fallaron 2 tests de resume que en serie pasan. La hipótesis es que la búsqueda de huérfanos por ID de conversación ve procesos con el mismo ID fijo de otro proceso de test.

## Goals / Non-Goals

**Goals:**
- Que ningún test espere en tiempo real un tope de producción, salvo un test `:slow` por contrato.
- Que la suite se pueda correr en procesos paralelos sin duplicar tests ni interferir entre procesos.
- No cambiar ningún tope visible al usuario ni el comportamiento observable de los scripts en el host remoto.

**Non-Goals:**
- Un reloj virtual para procesos externos: `timeout`, `sleep` de shell y las señales usan el reloj del kernel y no se pueden simular desde Emacs.
- Simular el disparo de timers del C de Emacs: se sigue usando `claude-manager-test-run-timers`.
- Cambiar el runner de CI, la matriz o el número de jobs.

## Decisions

**D1. Reloj y espera inyectables solo en los bucles de polling (tipo 1).** Los dos bucles de polling leen la hora con `claude-manager-now` y duermen con una función nueva, `claude-manager-sleep-function` (por defecto `#'sleep-for`), junto al reloj en `claude-manager-model.el`. El helper de tests ofrece una espera falsa que hace avanzar el reloj falso la cantidad pedida, así que "esperar 10 s" tarda lo que tardan las consultas stub.
- Alternativa descartada: `cl-letf` sobre `float-time` y `sleep-for` en cada test. Es frágil (afecta a todo lo que llame esas funciones, como ERT o los timers) y oculta la dependencia.
- Alternativa descartada: inyectar también en los bucles de tipo 2. Ahí el deadline se mide contra un proceso real. Con un reloj falso, Emacs se rendiría antes de que el proceso llegue al estado que el test quiere probar, y el test dejaría de verificar la interacción con el proceso. Para esos bucles se usa D2.

**D2. Timeouts `defconst` → `defvar` internos, y tests de integración con valores cortos.** El cambio deja explícito que se pueden rebajar con `let` y evita el aviso del compilador por enlazar una constante. Los tests de tipo 2, de scripts y de host remoto se corren con topes de 1 a 2 s. El valor de producción no cambia.
- Alternativa descartada: `defcustom`. Los topes son parte del contrato con los specs y con el tope de ssh, no una preferencia del usuario. Exponerlos invitaría a romper las relaciones de D4.

**D3. Los scripts generados reciben los tiempos como argumentos.** `core--stop-background-script`, el limpiador remoto y `end-orphan` interpolan sus tiempos (`timeout 14/5/3`, la espera de 10 s, los `sleep 5`, la gracia antes del KILL) desde las variables de D2, citados como enteros. El texto del script con los valores por defecto queda igual al actual, byte a byte, y un test lo comprueba, así que el comportamiento en el host remoto no cambia.

**D4. Las relaciones entre topes se prueban en un test instantáneo, y el valor real en un único test `:slow` por contrato.** Un test unitario sin procesos verifica:
- el tope total del script de parada es menor que el tope de ssh;
- los tiempos internos (`5 + n×3`) caben en el tope total;
- el resume se rinde en 17 s o menos;
- el preflight se rinde en 10 s o menos y la limpieza remota en 15 s o menos, como fijan los specs de `remote-sessions`.

Por cada contrato con tiempo visible queda un solo test que lo mide con el valor real, marcado `:slow`: script de parada, limpieza remota, preflight, título remoto y resume. Las variantes dash/bash de esos tests corren con topes cortos, salvo una.

**D5. Separar helpers de tests e IDs únicos por proceso.** Las macros y funciones compartidas de `core-test.el`, `remote-core-test.el` y `hook-script-test.el` pasan a `test/*-helper.el`, y ningún archivo de test vuelve a hacer `require` de otro archivo de test. Un test comprueba esa regla. Los IDs de conversación y los IDs cortos que el código busca en la tabla de procesos se generan por proceso (con el pid y un contador) en vez de ser constantes.

**D6. `make test` corre un Emacs por archivo con `make -j`.** Cada archivo es un objetivo que escribe su log en `test/.logs/` (ignorado por git); `make test` los une en un log y falla si falla alguno. El paralelismo lo decide `-j` (en CI, `-j$(nproc)`). Se mantienen `make test-unit` y `make test-bench`, y `make test-serial` conserva el modo actual de un solo proceso para depurar. `check-skips` lee el log unido. D5 garantiza que no haya tests repetidos, y un test de la suite de CI comprueba que no aparecen nombres repetidos en el log.
- Alternativa descartada: varios jobs de CI. Cada job vuelve a pagar unos 40 s de setup y suma YAML, y el runner ya tiene 4 vCPU, casi todas ociosas mientras los tests esperan.

**D7. Decisiones tomadas al planificar los tests (16-12).**
- La espera falsa se instala sola dentro de `claude-manager-test-with-clock`, junto al reloj falso. Así ningún bucle de polling puede quedar colgado con el reloj congelado. `claude-manager-kill` registra `killed-at` con `claude-manager-now`. Los tests de kill→resume remoto esperan en tiempo real, con tiempos cortos del watcher, a que el grupo remoto termine antes de retomar. Un test nuevo cubre el caso en que el huérfano termina durante la espera.
- `:slow` queda reservado para los 5 tests de contrato con valores reales (resume, script de parada, limpieza remota, preflight, título remoto). Se quita de los demás tests que lo llevan hoy. Todos ellos son también `:integration`, así que `make test` y `make test-unit` eligen los mismos tests que antes.
- El test de relaciones del script de parada comprueba ambas relaciones: `stop + agents < tope` (al menos una consulta después de un stop colgado) y `stop + 3×agents ≤ tope`.
- Si un archivo de test falla, `make test` igual corre los demás, deja el log unido completo y termina con error.
- El tope de 15 s de la llamada ssh, hoy un literal en dos `let`, pasa a ser una variable (`claude-manager-core--remote-call-cap`) para que D4 pueda compararlo.

## Risks / Trade-offs

- [Con topes cortos, un runner lento hace fallar tests que hoy pasan] → Usar topes cortos pero no mínimos (1 a 2 s, nunca menos de 10 veces el intervalo de polling). Medir 5 ejecuciones y revisar si hay fallos intermitentes antes de aceptar.
- [Un tope se acorta sin querer en producción] → El test de D3 compara byte a byte el script con los valores por defecto, y el de D4 compara los valores por defecto con los specs.
- [Correr en paralelo saca a la luz más carreras como la de los IDs fijos] → Es información útil, no ruido. Cada fallo nuevo se resuelve con aislamiento (D5), no volviendo a serie. Queda `make test-serial` para comparar.
- [Los procesos en paralelo compiten por CPU y alargan los tests con procesos reales] → Aceptado: el trabajo es casi todo espera. Se medirá la mediana y el peor caso.
- [Las estimaciones (~2 min) no se cumplen] → La aceptación se basa en números medidos, no en la estimación. Si A sola ya baja suficiente, B puede quedar opcional.

## Migration Plan

Solo afecta a tests, Makefile y CI. Se revierte con `git revert` del merge. `make test-serial` sigue disponible como alternativa sin paralelismo.

## Open Questions

- ¿Qué valor de `-j` conviene en CI (4, o `$(nproc)`)? Se decide con la medición de 5 ejecuciones y no cambia las tareas.
