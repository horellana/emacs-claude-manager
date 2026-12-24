# Proposal

## Why

`batch-idle-terminal-output` bajó mucho la CPU de Emacs, y nada avisaría si un cambio posterior lo estropea. Las mediciones se hicieron a mano con scripts que no están en el repo, y los benchmarks que ya existen (`make test-bench`) no corren en CI.

## What Changes

- El banco de medición pasa al repo: un Emacs gráfico en un compositor sin pantalla, a 3840x2128, con un programa falso que anima la terminal.
- Un comando compara dos versiones del código en la misma máquina, alternando rondas, y da la diferencia con su dispersión.
- Un workflow nuevo lo corre en cada pull request a `main` y compara el PR con `main`. No corre en los PR a `dev`.
- El CI usa un Emacs PGTK compilado con el parche de daños de pantalla, que se guarda en el repo. El binario no: se compila y queda en la caché de GitHub.
- Al principio el resultado es solo informativo. Bloquear un merge queda para cuando haya datos del ruido real.
- La suite normal sigue con el Emacs sin parche, que es el que tiene cualquier usuario.

## Capabilities

### New Capabilities

Ninguna. El cambio no altera el comportamiento del paquete, solo sus herramientas de desarrollo (`skip_specs: true`).

### Modified Capabilities

Ninguna.

## Impact

- Nuevos: carpeta `bench/`, `.github/workflows/bench.yml` y objetivos en el `Makefile`.
- `README.md`: cómo medir y cómo leer el resultado.
- El check obligatorio `test (31.1)` no cambia.
- Consumo de CI: un job por PR a `main`, y una compilación de Emacs cuando falte en la caché.
- Depende de `batch-idle-terminal-output`.
