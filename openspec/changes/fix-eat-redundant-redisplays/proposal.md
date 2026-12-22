# Proposal

## Why

Con sesiones de Claude Code activas, Emacs gasta mucha CPU aunque en pantalla solo cambie el spinner. En Emacs PGTK cada redisplay repinta la ventana entera, y la terminal de cada sesión provoca tres redisplays por cada salida de Claude Code: uno es necesario y los otros dos no muestran nada nuevo. Las sesiones cuyo buffer no se ve cuestan casi lo mismo.

En una reproducción aislada (Emacs 31.1 PGTK con `-Q`, ventana de 3490×1931, 4 actualizaciones por segundo, 6 s por caso, tres casos en paralelo), quitar los dos redisplays sobrantes bajó la CPU de 72 % a 31 % con la sesión visible, y de 59 % a 23 % con la sesión oculta.

## What Changes

- Cada salida de Claude Code se dibuja al leerla, sin un segundo redisplay posterior.
- La terminal de una sesión deja de programar tras cada salida la corrección de anotaciones de prompt de shell, que las sesiones ya tienen desactivadas.
- Solo afecta a los buffers de sesión de claude-manager. Las demás terminales eat del usuario no cambian.

Fuera de alcance: el coste de repintar la ventana completa en PGTK y el coste de cada paso de scroll, que este change no reduce.

## Capabilities

### New Capabilities

### Modified Capabilities
- `session-terminal`: nuevo requisito "Sin trabajo de dibujo sobrante".

## Impact

- Código: `claude-manager-host-eat.el`.
- Tests: `test/claude-manager-host-eat-test.el`.
- Docs: ninguna; no hay opciones ni teclas nuevas.
- El change `fix-eat-row-only-cursor`, en curso en otra rama, toca los mismos archivos: puede haber un conflicto pequeño al fusionar.
