# Proposal

## Why

Ningún check automático bloquea un PR hacia `dev` o `main`: la suite (`make compile && make lint && make test`) solo corre en la máquina del autor, con el Emacs 31.1 de Guix. Además, el paquete declaraba `Package-Requires: ((emacs "30.1") ...)` sin haberlo probado nunca; el primer run de CI mostró que `make lint` falla en 30.1, y el usuario decidió soportar solo Emacs 31.x. Un workflow de GitHub Actions en cada PR cierra el hueco.

## What Changes

- Nuevo workflow `.github/workflows/ci.yml` que corre en `pull_request` hacia `dev` y `main` (más `workflow_dispatch`), con un job `test` en matriz sobre Emacs 31.1 (una entrada, para poder añadir versiones sin renombrar el check).
- Cada job ejecuta, en orden: comprobar que no corre como root, `make compile`, `make lint`, `make test` y una verificación de que los tests saltados están todos en una lista permitida.
- La lista permitida contiene solo dos tests: el de host ssh real (`claude-manager-real-host-preflight-and-remote-events-reach-the-local-server`) y T28 (`claude-manager-host-eat-nw-height-changes-are-followed-with-the-old-package-loaded-and-in-use`).
- Endurecimiento del workflow: `permissions: contents: read`, actions fijadas por SHA, `timeout-minutes` por job, `persist-credentials: false` y `concurrency` que cancela la ejecución anterior del mismo PR.
- La protección de ramas de `dev` y `main` (check obligatorio, rama al día) queda documentada como comando `gh api`; se aplica solo con aprobación explícita del usuario.
- **BREAKING**: `Package-Requires` sube de Emacs 30.1 a 31.1, y el README lo refleja.

## Capabilities

### New Capabilities

Ninguna. CI es tooling del repositorio y no cambia el comportamiento del paquete; el cambio declara `skip_specs: true`.

### Modified Capabilities

Ninguna.

## Impact

- Archivos nuevos: `.github/workflows/ci.yml` y, si hace falta, un script pequeño para la verificación de skips.
- Posibles retoques en `Makefile` o README (sección de desarrollo / CI).
- `claude-manager.el`: `Package-Requires` pasa a `(emacs "31.1")`.
- Configuración de GitHub: protección de ramas en `dev` y `main` (manual, con aprobación).
- Sin secretos ni claves de API: CI nunca ejecuta `claude` real (el harness usa un stub).
