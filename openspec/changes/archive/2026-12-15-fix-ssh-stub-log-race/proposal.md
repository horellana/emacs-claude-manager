# Proposal

## Why

El test `claude-manager-remote-sessions-never-open-a-tramp-connection` (T84) falló en 1 de 7 runs de CI con `(error "Invalid base64 data")`, sin ningún cambio relacionado. La causa está en la infraestructura de tests, no en el paquete: el stub de ssh (`test/bin/ssh-stub`) añade cada llamada a un único log compartido, y `claude-manager-remote-test-calls` lo lee y decodifica mientras otros stubs siguen escribiendo.

La escritura no es atómica. Lo medí con `strace` sobre un bloque de 30 KB:
- con bash (el `/bin/sh` de Guix) el `printf` sale en trozos de 4096 bytes;
- con dash (el `/bin/sh` de Ubuntu) sale en dos `write`: el bloque y luego el salto de línea.

Hay dos fallos posibles:
- el lector ve una línea a medias;
- dos stubs concurrentes intercalan sus bloques, y la corrupción queda permanente en el log.

Las llamadas de lanzamiento llevan argumentos grandes (el script del hook embebido en `--settings`), así que el riesgo es real en todos los tests remotos que leen el log (18 usos).

Un test inestable bloquea merges, porque `test (31.1)` es obligatorio en `dev` y `main`.

## What Changes

- El stub escribe cada registro (una llamada, o la salida de una llamada) en su propio archivo dentro de un directorio de log. Primero escribe un temporal y luego hace `mv` en el mismo directorio, que es atómico. Así ningún lector ve un registro a medias y dos escritores nunca comparten archivo.
- `claude-manager-remote-test-calls` lee ese directorio y devuelve las llamadas en el mismo formato y orden que hoy.
- Los demás usos del log se adaptan:
  - el preflight reconoce los procesos stub por `SSH_STUB_LOG` en su entorno;
  - el test de contraseñas busca la contraseña en el log, y ahora la busca en los archivos del directorio.
- Un test nuevo de estrés reproduce la corrupción antes del arreglo.

## Capabilities

### New Capabilities

Ninguna.

### Modified Capabilities

Ninguna. Solo cambian la infraestructura de tests y el stub; se declara `skip_specs: true`.

## Impact

- `test/bin/ssh-stub`.
- `test/claude-manager-remote-test-helper.el`: variable y parser del log.
- `test/claude-manager-ssh-stub-test.el` (T10 y la búsqueda de la contraseña) y `test/claude-manager-remote-preflight-test.el`, si necesitan ajustes.
- Ningún cambio en el código del paquete.
