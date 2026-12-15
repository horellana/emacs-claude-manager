# Tasks

## 1. Verificación de skips

- [ ] 1.1 Escribir `.github/scripts/check-skips` (D6). Recibe la salida de `make test` y la allowlist, extrae los nombres de las líneas `  SKIPPED  <nombre>` y falla si:
  - aparece un skip fuera de la lista, o
  - falta la línea `Ran N tests`.

  Se verifica con tests ERT en `test/claude-manager-ci-skips-test.el`, sobre fixtures de salida en `test/fixtures/ci/`, que cubren:
  - sin skips;
  - solo skips permitidos;
  - un skip no permitido;
  - salida sin resumen (falla);
  - un nombre permitido que es prefijo de otro no permitido (falla).
- [ ] 1.2 Crear la allowlist `.github/ci-allowed-skips` con los dos nombres de D6. Se verifica corriendo el script contra la salida real de `make test` en local: sale con 0.

## 2. Workflow

- [ ] 2.1 Comprobar qué versión de transient trae Emacs 30.1 (D3) y registrarla en `design.md`. Si es menor que 0.7, el job 30.1 instala transient desde GNU ELPA. Se verifica con `(package-get-version)`, o con `transient-version` en un Emacs 30.1, dentro de un run de `workflow_dispatch` o de un job de diagnóstico temporal.
- [ ] 2.2 Escribir `.github/workflows/ci.yml` según D1–D8:
  - triggers `pull_request` hacia `dev` y `main`, y `workflow_dispatch`;
  - `concurrency`;
  - `permissions: contents: read`;
  - matriz 30.1 y 31.1 con `fail-fast: false`;
  - actions fijadas por SHA con la versión en un comentario;
  - `persist-credentials: false` y `timeout-minutes: 20`;
  - instalación apt y comprobación con `command -v`;
  - dependencias Lisp en `EMACSLOADPATH`;
  - pasos: `id -u` distinto de 0, `make compile`, `make lint`, `make test | tee` y `check-skips`.

  Se verifica con `actionlint`, si está disponible, y con la revisión del diff.
- [ ] 2.3 Documentar en `README.md` (sección de desarrollo) qué corre el CI, con qué versiones de Emacs, la allowlist de skips y cómo añadir un skip permitido. Se verifica con la revisión del diff del README.

## 3. Integración

- [ ] 3.1 Abrir el PR hacia `dev` y confirmar que `test (30.1)` y `test (31.1)` corren y terminan en verde. Si 30.1 falla por incompatibilidad, aplicar la regla de la proposal: los arreglos pequeños van en este cambio, con test, y los grandes van a un cambio aparte. Se verifica con los checks verdes del PR.
- [ ] 3.2 Comprobar que el CI detecta fallos. En una rama desechable, sin mergear:
  - un test roto hace fallar el job;
  - un skip nuevo no permitido hace fallar `check-skips`.

  Se verifica con los dos runs en rojo, enlazados en el PR.
- [ ] 3.3 Con la aprobación explícita del usuario, activar la protección de `dev` y `main` (D9):

  ```
  gh api -X PUT repos/horellana/emacs-claude-manager/branches/<rama>/protection \
    -H "Accept: application/vnd.github+json" \
    --input - <<'EOF'
  {"required_status_checks":{"strict":true,"contexts":["test (30.1)","test (31.1)"]},
   "enforce_admins":false,"required_pull_request_reviews":null,"restrictions":null}
  EOF
  ```

  Se verifica con `gh api repos/horellana/emacs-claude-manager/branches/<rama>/protection`, que muestra los dos checks y `strict: true`.

## Workflow follow-up

- Archivar el cambio cuando el PR esté mergeado a `dev` y `main`.
