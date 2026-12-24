# Tasks

## 1. Núcleo asíncrono de ejecución (D3)

- [x] 1.1 Implementar `claude-manager-remote--run-async`:
  - con REMOTE ejecuta el comando por ssh; con REMOTE nil, por `sh -c`;
  - llama al callback una sola vez con `(EXIT STDOUT STDERR)`;
  - tiene timeout, y en ese caso `EXIT` es nil y el proceso se mata.

  Verificar con tests de integración que usan el ssh-stub y `sh` real:
  - salida y código de salida;
  - stdin;
  - timeout, sin proceso vivo después;
  - el callback se llama una sola vez;
  - Emacs sigue respondiendo durante un comando de 5 s.
- [x] 1.2 Reimplementar `claude-manager-remote--run` como envoltorio síncrono sobre `--run-async`, con el mismo contrato y el mismo timeout. Verificar que los tests existentes del preflight, `end-orphan` y la verificación de la contraseña pasan sin modificarlos.

## 2. Script de medición y parser (D2)

- [x] 2.1 Escribir el script POSIX `sh` de medición: salidas `COMMON`, `WT`, `INSIDE` y los códigos de error 3, 4 y 5. Verificar con tests de integración sobre repos temporales reales:
  - sin worktrees;
  - dos worktrees en `.claude/worktrees/`;
  - un worktree en `../otro`, que no cuenta;
  - un worktree prunable, que no cuenta;
  - una sesión dentro de un worktree (`INSIDE`);
  - hardlinks entre worktrees, que cuentan una sola vez;
  - un directorio fuera de git;
  - una ruta con espacios.

  Ejecutar cada caso bajo `dash` y `bash`.
- [x] 2.2 Implementar el parser de la salida del script hacia `(:common :count :kb :inside-paths)`. Verificar con tests unitarios:
  - líneas desconocidas ignoradas;
  - salida vacía;
  - salida truncada;
  - código de salida distinto de 0, que cuenta como fallo.
- [x] 2.3 Probar el script en remoto con el ssh-stub, envuelto con `claude-manager-remote--login-command`. Verificar que el resultado coincide con el caso local y que no se abre ninguna conexión TRAMP.

## 3. Caché, disparo e intervalo (D4, D5)

- [x] 3.1 Implementar la caché por clave de repo `(host . git-common-dir)`, con el mapeo `(host . dir)` → repo. Verificar con tests unitarios:
  - dos sesiones del mismo repo convergen al mismo estado;
  - la misma ruta en hosts distintos da claves distintas;
  - la marca `*` se asigna solo a la sesión dentro de un worktree.
- [x] 3.2 Implementar el scheduler con el reloj inyectable `claude-manager-clock-function` y el ejecutor de cálculo inyectable. Verificar con tests unitarios:
  - intervalo mínimo de 60 s, que tras eventos seguidos termina en un único recálculo;
  - nunca dos cálculos simultáneos;
  - un evento durante un cálculo marca el repo como sucio y lo relanza al terminar;
  - el refresco forzado se salta el intervalo;
  - las sesiones MUERTAS no disparan cálculos;
  - sin eventos no hay cálculos.
- [x] 3.3 Conectar `Stop`, `SubagentStop` y `SessionEnd` en `claude-manager-events.el` para que marquen el repo y difieran el scheduler. Verificar:
  - con un test, que el handler retorna sin lanzar procesos;
  - que el test de latencia del handler de eventos sigue por debajo de 50 ms.
- [x] 3.4 Implementar el fallo y el timeout de 30 s: se conserva el último valor con `?` y no hay reintento hasta el siguiente evento. Verificar con tests:
  - un `du` lento simulado (`sleep`) cancela a los 30 s, con el timeout rebindeado a un valor corto en el test;
  - un `git` ausente en PATH da `?`;
  - un cálculo correcto tras un fallo quita la marca `?`.

## 4. Panel y comandos (D6)

- [x] 4.1 Implementar el formateo puro de la celda `WT`. Verificar con una tabla de casos:
  - `2 1.2G`, `3 340M`, `1 12K`;
  - con `*`, con `?`, con `*` y `?`;
  - `…`;
  - celda vacía cuando `n = 0`, la sesión está MUERTA o nunca se calculó;
  - límites de 10 y de 1024 en cada unidad.
- [x] 4.2 Añadir la columna `WT` (ancho 8, entre Ctx y Host) al formato y a las entradas del panel. Verificar con tests del panel que el encabezado incluye `WT` y que la fila muestra el valor de la caché.
- [x] 4.3 Hacer que `claude-manager-refresh` (`g`) fuerce el recálculo de los repos de las sesiones vivas sin repetir ninguno. Verificar con un test que dos sesiones del mismo repo provocan un solo cálculo.
- [x] 4.4 Documentar la columna `WT` en `README.md`:
  - qué cuenta (solo `.claude/worktrees/`);
  - que el valor es por repo;
  - las marcas `*` y `?`;
  - cuándo se recalcula.

  Actualizar las capturas del panel si las hay. Verificar que el texto coincide con el comportamiento de los tests.

## 5. Verificación integral

- [x] 5.1 Correr `make compile && make lint && make test` bajo `guix shell --pure -m manifest.scm`. Verificar que no hay fallos y que no aparecen skips fuera de `.github/ci-allowed-skips` (con `check-skips`).
- [x] 5.2 Prueba manual en el Emacs del usuario:
  - una sesión local con `claude --worktree` muestra `1 <tamaño>*`;
  - otra sesión del mismo repo muestra el mismo valor sin `*`;
  - una sesión remota en `mac` muestra su valor;
  - `g` recalcula.

  Anotar el resultado en el PR.

  Resultado (2026-12-24, Emacs aislado, sesiones reales): la primera pasada falló en `mac`, que mostraba `?`, porque el `/bin/sh` de macOS (bash 3.2) no acepta los `case` con patrones sin `(` dentro de `$(...)`. Con el arreglo pasan los cuatro puntos: `1 2.9M*` y `1 2.9M`, tanto en local como en `mac`, y `1 4.8M` tras añadir 2 MB y pulsar `g`. El worktree se creó con `claude --worktree` y la sesión se abrió dentro desde el panel.

## Workflow follow-up

- Crear el change aparte para migrar el preflight, `end-orphan` y la verificación de la contraseña a `--run-async`.
- Archivar el change tras el merge a dev.
