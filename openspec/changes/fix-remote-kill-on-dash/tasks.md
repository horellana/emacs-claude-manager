# Tasks

## 1. Script portable para terminar el huérfano

- [x] 1.1 Añadir `dash` a `manifest.scm`. Se verifica con `guix shell --pure -m manifest.scm -- dash -c 'echo ok'`.
- [x] 1.2 Extraer `claude-manager-core--end-orphan-script (pgid)` y cambiar las órdenes a `kill -TERM -PGID` y `kill -0 -PGID` (D1, D2). Se verifica con tests nuevos que ejecutan el script con `dash` y con `bash` contra un grupo real:
  - el grupo termina y el script sale con 0;
  - un grupo que ignora TERM hace que el script salga con 1;
  - un PGID que ya no existe sale con 0.

  Los tests deben fallar con dash antes del arreglo.
- [x] 1.3 Confirmar que T100 y T101 de `test/claude-manager-remote-core-test.el` siguen pasando con el `/bin/sh` local, y que la suite completa pasa: `guix shell --pure -m manifest.scm -- make compile lint test`.

## 2. Integración

- [ ] 2.1 Abrir el PR hacia `dev`. Tras el merge, integrar `dev` en `ci/add-github-ci` y confirmar que `test (31.1)` del PR #19 queda en verde, con T100 y T101 pasando en el runner de Ubuntu.

## Workflow follow-up

- Archivar el cambio cuando el PR esté mergeado.
