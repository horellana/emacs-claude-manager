# Tasks

## 1. Línea base

- [ ] 1.1 Guardar en `openspec/changes/speed-up-ci-tests/baseline.md` los números medidos con los que se compara el cambio:
  - CI: job con mediana 623 s y peor caso 640 s, paso `Test` con mediana 574 s y peor caso 597 s (8 ejecuciones del 16-12);
  - los 20 tests más lentos de la ejecución 49707407242;
  - local: `make test` en serie, 532 s, 668 tests, 2 skips.

  Se verifica con el archivo en el diff y con los IDs de las ejecuciones citadas.

## 2. Planificador inyectable (D1)

- [ ] 2.1 Añadir `claude-manager-run-at-time-function` (por defecto `#'run-at-time`) junto a `claude-manager-clock-function` en `claude-manager-model.el`, con los envoltorios `claude-manager-run-at` (SECS FN &rest ARGS → timer) y `claude-manager-cancel-timer`. Añadir a `test/claude-manager-test-helper.el` una cola de timers falsa que se instala sola con `claude-manager-test-with-clock`: avanzar el reloj N s dispara en orden los timers vencidos, sin esperas reales, y cancelar quita el timer de la cola. Se verifica con tests del helper:
  - un timer a 10 s se dispara al avanzar 10 s y no antes (no se dispara al avanzar 9.9 s);
  - el avance tarda menos de 0.1 s reales;
  - varios timers se disparan en orden de vencimiento;
  - un timer cancelado no se dispara;
  - fuera del helper, la función es `run-at-time`.
- [ ] 2.2 Pasar por `claude-manager-run-at` y `claude-manager-cancel-timer` los timers de una sola vez:
  - remote.el: el timeout de `--run-async`, la vida de la contraseña y el timeout de `--read-remote-transcript`;
  - core.el: el guardado diferido;
  - events.el: el redibujado diferido;
  - host-eat.el: la resincronización;
  - worktrees.el: los timers de cálculo, y su cancelación.

  Quedan afuera el timer idle del título y el tick repetido del panel (D1). Convertir al reloj falso los tests de timeout de esos timers: el ssh asíncrono que no responde, el título con ssh colgado (salvo el test `:slow` de contrato de 4.2) y el cálculo de worktrees que no bloquea. Se verifica con esos tests en verde, cada uno por debajo de 1 s, con los mismos resultados que hoy (callback una sola vez, valor nil, proceso muerto), y con la suite completa en verde.

## 3. Timeouts let-bindables y scripts parametrizados (D2, D3)

- [ ] 3.1 Convertir en `defvar` internos los `defconst` de tiempo de `claude-manager-core.el` y `claude-manager-remote.el`, sin cambiar sus valores. Se verifica con `make compile` sin avisos y con la suite en verde.
- [ ] 3.2 Parametrizar los tiempos de `core--stop-background-script` (`timeout 14/5/3` y la espera de 10 s) desde variables. Se verifica con:
  - un test que compara byte a byte el script con valores por defecto contra el texto actual;
  - los tests de `stop-background-script-test.el` con topes cortos, todos por debajo de 3 s cada uno.
- [ ] 3.3 Parametrizar los tiempos del limpiador del host remoto (core.el:258, los `sleep 5`) y del script `end-orphan` (la gracia antes del KILL). Se verifica con:
  - un test byte a byte con los valores por defecto;
  - los tests de "ssh killed / k leaves nothing on the host" y de `end-orphan-script-test.el` con topes cortos, por debajo de 3 s cada uno.
- [ ] 3.4 Rebajar con `let` los topes de los tests de tipo 2:
  - preflight y verify-password con host mudo;
  - título remoto con ssh colgado;
  - los tests de resume que se rinden;
  - `core--local-agents` colgado.

  Se verifica con esos tests por debajo de 3 s cada uno.

## 4. Contrato real preservado (D4)

- [ ] 4.1 Añadir un test unitario, sin procesos, de las relaciones entre los topes por defecto: script de parada < tope de ssh, tiempos internos dentro del tope total, resume ≤ 17 s, preflight ≤ 10 s y limpieza remota ≤ 15 s (spec `remote-sessions`). Se verifica viendo que el test falla si cualquier valor por defecto rompe una relación (comprobado a mano una vez) y pasa con los valores actuales.
- [ ] 4.2 Dejar un único test `:slow` con valores reales por contrato: script de parada (una shell), limpieza remota, preflight, título remoto y resume. Retirar las demás esperas reales redundantes. Se verifica con `grep` de `:slow` (5 tests como máximo) y con esos tests en verde dentro de su tope real.

## 5. Aislamiento para correr en paralelo (D5)

- [ ] 5.1 Mover las macros y funciones compartidas de `core-test.el`, `remote-core-test.el` y `hook-script-test.el` a módulos `test/*-helper.el`. Ningún archivo `*-test.el` puede hacer `require` de otro `*-test.el`. Se verifica con:
  - un test que recorre `test/*-test.el` y falla si encuentra ese `require`;
  - correr cada archivo por separado, de modo que la suma de tests ejecutados sea 668 (o el total nuevo, sin duplicados).
- [ ] 5.2 Hacer únicos por proceso de Emacs los IDs de conversación e IDs cortos fijos de los helpers remotos (`claude-manager-test-bg-claude-id` y similares). Se verifica corriendo dos veces en paralelo los archivos `remote-core-test.el` y `remote-ssh-test.el`, 5 veces seguidas: `resume-handles-the-background-session-before-the-orphan` y `resume-accepted-stops-the-remote-background-session-before-launching` no fallan nunca.

## 6. `make test` en paralelo (D6)

- [ ] 6.1 Reescribir el `Makefile` para que haya:
  - un objetivo por archivo de test, con su log en `test/.logs/` (ignorado en `.gitignore`);
  - `make test` que los une en un único log y falla si algún archivo falla;
  - `make test-serial` con el modo actual de un solo proceso;
  - `make test-unit` y `make test-bench` igual que hoy.

  Se verifica con `make -j4 test` en verde y el log unido con 668 resultados y 2 skips, con `make test-serial` en verde, y con `make test` fallando cuando se rompe un test a propósito (sin commitear).
- [ ] 6.2 Añadir a `check-skips`, o al test de CI correspondiente, una comprobación que falle si un nombre de test aparece dos veces en el log unido. Se verifica con un caso en `claude-manager-ci-skips-test.el`.
- [ ] 6.3 Hacer que el paso `Test` de `.github/workflows/ci.yml` corra `make -j<N> test` y pase el log unido a `check-skips`, manteniendo la regla de no correr como root. Actualizar la sección de desarrollo del `README.md` (cómo correr en paralelo y en serie). Se verifica con `actionlint` si está disponible y con la revisión del diff.

## 7. Integración y medición

- [ ] 7.1 Abrir el PR hacia `dev` y conseguir 5 ejecuciones verdes de CI (con `workflow_dispatch` para repetir). Registrar en `baseline.md` la mediana y el peor caso del job y del paso `Test`, frente a la línea base, con el mismo número de tests y los mismos 2 skips permitidos. Fijar `-j` según esos números (pregunta abierta del diseño). Se verifica con la tabla antes/después en `baseline.md` y en la descripción del PR.

## Workflow follow-up

- Archivar el cambio cuando el PR esté mergeado en `dev` y en `main`.
