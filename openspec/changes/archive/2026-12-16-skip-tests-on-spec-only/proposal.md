# Proposal

## Why

El CI corre la suite completa (~10 min) en cada PR, aunque el PR solo toque artefactos de OpenSpec (p. ej. #32, que solo agrega `openspec/changes/speed-up-ci-tests/`). Esos PR no pueden romper el paquete, pero sí pueden dejar artefactos inválidos, y hoy nada los valida en CI.

## What Changes

- Un script `.github/scripts/ci-changes` que recibe la lista de archivos cambiados por stdin y responde si hay que correr los tests (algún archivo fuera de `openspec/`) y si hay que validar OpenSpec (algún archivo bajo `openspec/`). Con una lista vacía responde que sí a ambos: ante la duda, se prueba.
- Un job `changes` en `.github/workflows/ci.yml` que calcula los archivos del PR (`git diff --name-only --no-renames` entre la base y el commit de merge) y expone las dos respuestas. En `workflow_dispatch` siempre corre todo.
- El job `test (31.1)` deja de instalar, compilar y testear cuando el PR solo toca `openspec/`. El job sigue existiendo y termina en verde, para que el check obligatorio `test (31.1)` de la protección de `dev` y `main` reporte y el PR se pueda mergear.
- Un job nuevo `openspec` que, cuando el PR toca `openspec/`, instala el CLI de OpenSpec (versión fijada) y corre `openspec validate --all --strict --no-interactive`.

Fuera de alcance: saltar tests en PR que solo tocan `README.md` u otra documentación, y volver obligatorio el check `openspec` en la protección de ramas (requiere aprobación explícita del usuario; queda como seguimiento).

## Capabilities

### New Capabilities

Ninguna.

### Modified Capabilities

Ninguna. Es tooling del repositorio y no cambia el comportamiento del paquete; el cambio declara `skip_specs: true`.

## Impact

- `.github/workflows/ci.yml`: job `changes`, condición en los pasos de `test`, job `openspec`.
- Nuevo `.github/scripts/ci-changes` y sus tests en `test/claude-manager-ci-changes-test.el`.
- Sin secretos; el CLI de OpenSpec se instala desde npm con versión fijada y Node con `actions/setup-node` fijada por SHA.
