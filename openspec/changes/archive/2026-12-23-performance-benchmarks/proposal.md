# Proposal

## Why

`batch-idle-terminal-output` bajó mucho la CPU de Emacs, y nada avisaría si un cambio posterior lo estropea. Las mediciones se hicieron a mano con scripts que no están en el repo, y los benchmarks que ya existen (`make test-bench`) no corren en CI.

## What Changes

- El banco de medición pasa al repo: un Emacs gráfico en un compositor sin pantalla, a 3840x2128, con un programa falso que anima la terminal.
- Un comando compara dos versiones del código en la misma máquina, alternando rondas, y da la diferencia con su dispersión.
- Un workflow nuevo lo corre una vez por semana sobre `main`, y a mano, y compara con el último commit que salió bien. No corre en los pull requests, para no hacer más lento el paso a producción.
- Si hay una regresión, el workflow busca con `git bisect` el commit que la introdujo y falla para avisar. La misma búsqueda se puede lanzar en local.
- El CI usa un Emacs PGTK compilado con el parche de daños de pantalla, que se guarda en el repo. El binario no: se compila y queda en la caché de GitHub.
- La suite normal sigue con el Emacs sin parche, que es el que tiene cualquier usuario.

## Capabilities

### New Capabilities

Ninguna. El cambio no altera el comportamiento del paquete, solo sus herramientas de desarrollo (`skip_specs: true`).

### Modified Capabilities

Ninguna.

## Impact

- Nuevos: carpeta `bench/`, `.github/workflows/bench.yml` y objetivos en el `Makefile` para medir y para buscar una regresión.
- `README.md`: cómo medir y cómo leer el resultado.
- El check obligatorio `test (31.1)` no cambia.
- Consumo de CI: un job por semana, más la búsqueda si hay regresión y una compilación de Emacs cuando falte en la caché.
- Depende de `batch-idle-terminal-output`.
