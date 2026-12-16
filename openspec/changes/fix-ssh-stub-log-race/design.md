# Design

## Context

- `test/bin/ssh-stub` (`#!/bin/sh`) arma un bloque `CALL pid`, una línea base64 por cada argumento y `END`, y lo añade con `printf '%s\n' "$block" >> "$log"`. Al salir añade `EXIT pid code`.
- `claude-manager-remote-test-calls` lee el archivo entero, lo parte por líneas y llama a `base64-decode-string` en cada línea de un bloque abierto. Una línea truncada o mezclada lanza un error, y el test falla con "Invalid base64 data".
- Medido con `strace`, para un bloque de 30 KB:
  - bash hace un `write` de 7 bytes, luego trozos de 4096 bytes y un final de 4;
  - dash hace un `write` del bloque y otro de `\n`.

  Ninguno de los dos escribe el registro de una vez.

## Goals / Non-Goals

**Goals:**
- Que ningún lector pueda ver un registro a medias, ni dos escritores mezclar registros, con dash o con bash como `/bin/sh`.
- Que la API de los helpers (`claude-manager-remote-test-calls`, `-launch-calls` y `-preflight-calls`) siga devolviendo lo mismo: plists `(:pid :argv :exit)` en orden de llamada.

**Non-Goals:**
- Cambiar el código del paquete.
- Reintentar los tests inestables. Se arregla la causa.

## Decisions

### D1. Un archivo por registro, con escritura atómica

`SSH_STUB_LOG` pasa a nombrar un **directorio**. Cada registro se escribe en `"$log/.tmp.$$.<n>"` y luego se renombra con `mv` a `"$log/<ns>-<pid>-call"` o `"$log/<ns>-<pid>-exit"`, donde `<ns>` es `date +%s%N`. El renombrado dentro de un mismo sistema de archivos es atómico. Los archivos temporales empiezan por punto y el lector los ignora.

- Alternativa descartada: hacer tolerante al lector, ignorando la última línea incompleta o un bloque que no decodifica. No arregla el intercalado entre dos escritores, que corrompe el log para siempre.
- Alternativa descartada: `flock` alrededor del append. Protege a los escritores entre sí, pero el lector de Emacs no toma el lock y puede seguir viendo un registro a medias.

### D2. Orden y emparejamiento

- Las llamadas se ordenan por el nombre del archivo: primero `<ns>` y, si empata, el pid.
- `EXIT` se empareja por pid, como hoy, así que su orden relativo da igual.
- El formato interno del archivo de llamada no cambia (`CALL`, líneas base64, `END`). El parser reutiliza su lógica actual archivo por archivo.

### D3. Otros usos del log

- La variable `claude-manager-remote-test-log` apunta al directorio, y el helper lo crea antes de lanzar stubs.
- El preflight sigue reconociendo los procesos stub por `SSH_STUB_LOG=<ruta>` en su entorno. La ruta cambia pero sigue siendo única por test.
- El test que comprueba que la contraseña no aparece en ningún archivo recorre los archivos del directorio. Si no lo hiciera, `file-regular-p` sobre un directorio dejaría la comprobación vacía en silencio.

## Risks / Trade-offs

- [`date +%s%N` es de GNU.] → El stub solo corre en Linux, tanto en Guix como en CI. Si `%N` no se expande, el orden por pid sigue siendo estable dentro de un mismo test, pero se documenta en la cabecera del stub.
- [Un test de estrés es probabilístico.] → Usa muchas llamadas concurrentes con argumentos de más de 8 KiB, para que con bash la mezcla sea casi segura antes del arreglo. El writer debe mostrar que falla en local de forma repetible, por ejemplo 3 de 3 ejecuciones.
