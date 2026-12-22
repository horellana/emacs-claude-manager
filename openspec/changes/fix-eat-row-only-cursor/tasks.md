# Tasks

## 1. Posición del cursor

- [ ] 1.1 En `claude-manager-host-eat.el`, reescribir la salida del proceso de cada sesión según las decisiones 1 a 3 del diseño. Verificar con tests: (a) `ESC[nH` y `ESC[nf` dejan el cursor en la fila `n`, columna 1; (b) lo mismo con la secuencia partida en cualquier punto entre dos lecturas; (c) `ESC[H`, `ESC[n;mH`, `ESC[;mH`, las secuencias privadas y las de otra letra pasan intactas; (d) el estado retenido de una sesión no llega a otra; (e) una terminal eat ajena a claude-manager no cambia. Los tests existentes siguen en verde.

## 2. Verificación integrada

- [ ] 2.1 Ejecutar `make test` completo, `make lint` y `make compile`. Verificar que no hay fallos nuevos.
- [ ] 2.2 Prueba manual contra el Mac: retomar en Emacs una sesión remota que se veía desordenada. Verificar que se dibuja bien al retomarla, tras varios turnos y al cambiar el tamaño de la ventana, y que el scroll de la conversación responde.
