# Proposal

## Why

El job de CI pasó de ~370 s (15-12) a ~620 s (mediana de 8 ejecuciones verdes del 16-12, peor caso 640 s), y el paso `Test` es el 93 % de eso. En la ejecución 49707407242, 39 tests suman 423 s de 595 (71 %) porque esperan el timeout real de producción (10, 14, 15, 17 s) contra procesos o relojes reales; cada feature nueva con un tope suma más de 10 s por shell. El setup (Emacs, apt, ELPA) son solo ~40 s, así que cachear no resuelve el problema.

## What Changes

- **Planificador inyectable**: `claude-manager-run-at-time-function` (por defecto `run-at-time`), con los envoltorios `claude-manager-run-at` y `claude-manager-cancel-timer`, junto a `claude-manager-clock-function`. Una cola de timers falsa avanza con el reloj falso de los tests. Los timers de una sola vez con deadline o retardo (timeouts de ssh asíncrono y del título remoto, vida de la contraseña, guardado y redibujado diferidos, resincronización de eat, worktrees) pasan por el planificador, y sus tests corren en milisegundos. Es la base del change siguiente de operaciones asíncronas, que reescribirá como timers los bucles de polling con `sleep-for`; por eso este change no los toca y solo acorta sus tests (siguiente punto).
- **Timeouts let-bindables**: los `defconst` de tiempo (`core--kill-grace`, `--agents-timeout`, `--background-stop-wait`, `remote--preflight-timeout`, `--title-timeout`, `--connect-timeout`, …) pasan a `defvar` internos, y los scripts generados (`stop-background`, limpiador del host remoto, `end-orphan`) reciben sus tiempos (`timeout 14/5/3`, la espera de 10 s, los `sleep 5`) desde esas variables en vez de números literales. Los tests de integración los corren con valores cortos.
- **Contrato real preservado**: un test instantáneo verifica las relaciones entre los topes (p. ej. tope del script < tope de ssh; tope del resume ≤ 17 s; cotas de los specs: 10 s preflight, 15 s limpieza remota, 60 s a MUERTA). Se conserva un solo test `:slow` por contrato con los valores reales.
- **Tests aislados para correr en paralelo**: los archivos de test dejan de cargar tests de otros archivos (los helpers compartidos se separan en módulos `*-helper.el`), y los identificadores fijos de conversación que el código busca en la tabla de procesos (`claude-manager-test-bg-claude-id` y similares) pasan a ser únicos por proceso.
- **`make test` en paralelo**: un proceso Emacs por archivo con `make -j`, con el log unido para `check-skips`. CI sigue siendo un único job.
- **Medición antes/después**: la línea base es la de arriba; el cambio se acepta con la mediana y el peor caso de 5 ejecuciones de CI, sin perder ningún test de la línea base (764, ver baseline.md; el cambio suma tests nuevos) y con los mismos 2 skips permitidos.

Fuera de alcance: cachear apt o ELPA (ahorro medido ≤ 20 s), repartir en varios jobs, y correr `:slow` solo hacia `main` o en un cron.

## Capabilities

### New Capabilities

Ninguna.

### Modified Capabilities

Ninguna. Los topes visibles al usuario que fijan los specs (`remote-sessions`: 10 s, 15 s, 60 s) no cambian de valor; el cambio solo los hace inyectables para los tests. El cambio declara `skip_specs: true`.

## Impact

- `claude-manager-core.el`, `claude-manager-remote.el`: reloj/espera inyectables, `defconst` → `defvar`, scripts parametrizados.
- `test/`: helpers separados de los tests, IDs únicos, tests de deadline con reloj falso, tests de relaciones entre topes, retiro de esperas reales redundantes.
- `Makefile`: objetivo de test en paralelo y log unido; `.github/workflows/ci.yml` y, si hace falta, `.github/scripts/check-skips`.
- Sin dependencias nuevas, sin `claude` real ni claves de API.
