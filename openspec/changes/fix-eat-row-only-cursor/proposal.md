# Proposal

## Why

Una sesión remota en el Mac se ve desordenada dentro de eat: el texto se amontona en las primeras filas y pisa otras líneas. La causa es un bug de eat 0.9.4. La secuencia CUP admite omitir la columna: `ESC[50H` significa "fila 50, columna 1". eat toma ese único número como columna y deja el cursor en la fila 1. El `claude` del Mac usa esa forma corta; el local, en las pruebas hechas, manda siempre fila y columna, y por eso se ve bien.

Se comprobó de tres maneras: en eat aislado, `ESC[5H` lleva a la fila 1, columna 5; el desorden se reprodujo por ssh con el `claude` del Mac; y al reproducir los mismos bytes con `ESC[nH` cambiado por `ESC[n;1H`, la pantalla sale bien.

Este change reemplaza a `session-tui-fullscreen`, que suponía que el Mac dibujaba en línea por no tener `tui` configurado. Esa premisa era falsa: el `claude` del Mac entra en la pantalla alternativa también sin `tui`, y se desordena igual con la opción y sin ella.

## What Changes

- La terminal de cada sesión, local o remota, interpreta bien las secuencias de posición de cursor que solo llevan la fila (`ESC[nH` y `ESC[nf`), también cuando llegan partidas entre dos lecturas del proceso.
- Solo afecta a los buffers de sesión de claude-manager. Las demás terminales eat del usuario no cambian.
- Se retira la opción `claude-manager-tui`, que no llegó a publicarse.

## Capabilities

### New Capabilities

### Modified Capabilities
- `session-terminal`: nuevo requisito "Posición del cursor con solo la fila".

## Impact

- Código: `claude-manager-host-eat.el`.
- Tests: `test/claude-manager-host-eat-test.el` y, si hace falta, sus programas de prueba en `test/bin/`.
- Docs: ninguna; no hay opciones ni teclas nuevas.
