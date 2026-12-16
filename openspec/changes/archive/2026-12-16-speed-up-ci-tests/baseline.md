# Línea base

Números medidos antes del cambio. La aceptación (tarea 7.1) los compara con 5 ejecuciones de CI después del cambio, con el mismo número de tests y los mismos 2 skips permitidos.

## CI (GitHub Actions, `ubuntu-latest`, job `test (31.1)`)

Últimas 12 ejecuciones verdes con la suite completa, entre el 16-12 01:54 y 13:06 UTC:

| Ejecución | Rama | Job (s) | Paso `Test` (s) |
|---|---|---|---|
| 49803688778 | dev | 598 | 562 |
| 49800162888 | ci/skip-tests-on-spec-only | 588 | 542 |
| 49799938523 | feat/add-panel-faces | 609 | 569 |
| 49720432986 | feat/add-panel-faces | 587 | 552 |
| 49719580455 | chore/propose-speed-up-ci-tests | 599 | 539 |
| 49707407242 | dev | 640 | 597 |
| 49705827919 | chore/archive-fix-ssh-stub-log-race | 637 | 579 |
| 49705376336 | dev | 602 | 565 |
| 49703813802 | chore/archive-add-worktrees-column | 637 | 584 |
| 49703026364 | dev | 636 | 586 |
| 49701146967 | feat/add-worktrees-column | 607 | 564 |
| 49696878956 | dev | 609 | 569 |

- **Job:** mediana 608 s, peor caso 640 s.
- **Paso `Test`:** mediana 567 s, peor caso 597 s.
- El setup (setup-emacs, apt, ELPA) suma ~40 s.

La ejecución de referencia es 49803688778 (`dev` en `994d71c`): `Ran 764 tests, 762 results as expected, 0 unexpected, 2 skipped`, 561.8 s según ERT. 39 tests de más de 3 s suman 417 s (74 %).

Nota: la propuesta y las tareas citan 668 tests, que era el total cuando se escribieron. Después se mergearon `add-panel-faces` y `skip-tests-on-spec-only`, así que el número contra el que se compara ahora es 764.

## Los 20 tests más lentos (ejecución 49803688778)

| s | Test |
|---|---|
| 29.0 | claude-manager-stop-background-script-gives-up-in-time-and-leaves-nothing-when-claude-stop-hangs |
| 29.0 | claude-manager-stop-background-script-gives-up-in-time-and-leaves-nothing-when-claude-agents-hangs |
| 20.9 | claude-manager-stop-background-script-fails-after-ten-seconds-when-the-session-ignores-the-stop |
| 20.9 | claude-manager-stop-background-script-counts-an-unreadable-agents-list-as-still-running |
| 20.7 | claude-manager-stop-background-script-counts-a-failing-agents-query-as-still-running |
| 16.3 | claude-manager-remote-read-transcript-title-kills-an-unresponsive-ssh-and-calls-back-once-with-nil |
| 15.1 | claude-manager-core-stopping-a-local-background-session-is-capped-when-stop-hangs |
| 14.7 | claude-manager-resume-gives-up-within-seventeen-seconds-when-the-remote-stop-hangs |
| 11.4 | claude-manager-resume-with-stop-running-t-still-fails-when-the-remote-background-session-does-not-stop |
| 11.3 | claude-manager-resume-gives-up-when-the-remote-background-session-does-not-stop |
| 11.0 | claude-manager-a-local-ssh-killed-leaves-nothing-on-the-host-even-if-the-login-shell-does-not-exec |
| 10.9 | claude-manager-a-local-ssh-killed-by-any-signal-leaves-no-remote-process-or-socket |
| 10.8 | claude-manager-remote-preflight-gives-up-on-a-silent-host-within-ten-seconds |
| 10.8 | claude-manager-resume-gives-up-when-the-remote-process-ignores-term |
| 10.8 | claude-manager-resume-with-stop-running-t-still-fails-when-the-remote-orphan-ignores-term |
| 10.7 | claude-manager-killing-a-remote-session-with-k-leaves-no-process-or-socket-on-the-host |
| 10.7 | claude-manager-killing-with-k-leaves-nothing-on-the-host-even-if-the-login-shell-does-not-exec |
| 10.3 | claude-manager-remote-verify-password-gives-up-on-a-silent-host-within-ten-seconds |
| 10.2 | claude-manager-host-eat-nw-showing-and-splitting-a-finished-session-raises-no-error |
| 10.1 | claude-manager-end-orphan-script-fails-after-ten-seconds-when-term-is-ignored-under-dash |

## Local

Una ejecución de `guix shell --pure -m manifest.scm -- make test` en serie (16 núcleos), el 16-12:
- antes de `add-panel-faces`: 532 s, 668 tests, 2 skips;
- con `dev` + `ci-changes`: 561 s, 764 tests, 2 skips.

Prueba exploratoria con 4 procesos, uno por archivo: 299 s, pero ejecutó 1264 tests (duplicados por los `require` entre archivos de test) y falló en 2 tests de resume que en serie pasan. Es la motivación de D5; no sirve como medición.

## Después

5 ejecuciones verdes de CI de `perf/speed-up-ci-tests` (PR #43, rama con `dev` mergeado en `7693445`), el 16-12, con `make -j4 test`:

| Ejecución | Evento | Job (s) | Paso `Test` (s) |
|---|---|---|---|
| 49839538113 | pull_request | 155 | 102 |
| 49840256725 | workflow_dispatch | 151 | 111 |
| 49841038077 | workflow_dispatch | 167 | 127 |
| 49841818134 | workflow_dispatch | 171 | 123 |
| 49842595566 | workflow_dispatch | 178 | 119 |

En cada una: 868 tests, 0 fallos y los 2 skips permitidos (`check-skips` en verde), sin nombres repetidos.

| | Antes: mediana / peor caso | Después: mediana / peor caso | Cambio (mediana) |
|---|---|---|---|
| Job | 608 s / 640 s | 167 s / 178 s | −73 % |
| Paso `Test` | 567 s / 597 s | 119 s / 127 s | −79 % |

Se ejecutan todos los tests de la línea base (764) más los nuevos del cambio y de `add-panel-faces`. La pregunta abierta del diseño sobre `-j` se resuelve con `-j4`: el runner tiene 4 vCPU.
