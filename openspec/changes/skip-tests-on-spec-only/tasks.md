# Tasks

## 1. Script de cambios (D3, D4)

- [x] 1.1 Escribir los tests de `.github/scripts/ci-changes` en `test/claude-manager-ci-changes-test.el` y verlos fallar porque falta el script. Casos:
  - solo `openspec/…` → `tests=false`, `openspec=true`;
  - solo código → `tests=true`, `openspec=false`;
  - mezcla → ambos `true`;
  - lista vacía → ambos `true`;
  - una ruta `openspec` sin barra o `openspecx/…` cuenta como código;
  - líneas en blanco intercaladas no cuentan.
- [x] 1.2 Implementar `.github/scripts/ci-changes` y verificar que los tests de 1.1 pasan con `make test`.

## 2. Workflow (D1, D2, D4, D5)

- [x] 2.1 Agregar el job `changes` y condicionar los pasos del job `test (31.1)` a `needs.changes.outputs.tests`. El check se sigue llamando `test (31.1)`. Se verifica con `actionlint` si está disponible y con el PR: en este PR, que toca código, la suite corre completa.
- [x] 2.2 Agregar el job `openspec` (Node con `setup-node` fijado por SHA, `@fission-ai/openspec@2.4.1`, `openspec validate --all --strict --no-interactive`), condicionado a `needs.changes.outputs.openspec`. Se verifica con el PR: este PR toca `openspec/`, así que el job corre y pasa.
- [x] 2.3 Documentar en la sección de CI de `README.md` que los PR que solo tocan `openspec/` no corren la suite y sí se validan con OpenSpec. Se verifica con la revisión del diff.

## 3. Integración

- [x] 3.1 Comprobar con un PR de prueba que solo toca `openspec/` (rama desechable, sin mergear) que `test (31.1)` termina en verde en menos de 1 min sin correr la suite, que `openspec` corre, y que el PR queda mergeable. Se verifica con el run enlazado en el PR.

## Workflow follow-up

- Con aprobación explícita del usuario, decidir si `openspec` pasa a ser check obligatorio en `dev` y `main`.
- Archivar el cambio cuando el PR esté mergeado.
