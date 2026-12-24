# Proposal

## Why

Mientras Claude Code trabaja, su indicador animado escribe poco pero unas 20 veces por segundo. Cada escritura hace que eat procese la terminal y que Emacs vuelva a dibujar la ventana. En un banco aislado, una sola sesión visible así gasta un 40 % de un núcleo, y una oculta con 5000 líneas de historial, un 24 %. Nadie necesita ver esa animación a 20 fotogramas por segundo.

## What Changes

- Cuando el usuario no está interactuando con la terminal de una sesión, su salida se agrupa y se muestra unas 5 veces por segundo.
- Al teclear, pegar o hacer clic en ella, la terminal vuelve a mostrar cada salida en el acto, hasta un segundo después de la última entrada.
- Las consultas que Claude Code hace a la terminal se contestan sin esperar.
- Opción nueva `claude-manager-idle-output-interval` (0,2 s por defecto). Con `nil` se muestra siempre todo en el acto, como hasta ahora.
- Al terminar una sesión o matar su buffer no queda vivo ningún temporizador de su terminal. Hoy queda uno de eat hasta una hora.

## Capabilities

### New Capabilities

Ninguna.

### Modified Capabilities

- `session-terminal`: el requisito "Sin trabajo de dibujo sobrante" deja de exigir que cada salida se muestre al leerla cuando la terminal está en reposo. Se añaden requisitos sobre la respuesta inmediata al interactuar, las consultas, la integridad de la salida y el fin de la sesión.

## Impact

- `claude-manager-host-eat.el`: latencias de eat según la actividad, y limpieza de temporizadores.
- `test/claude-manager-host-eat-test.el`: cambian los tests que exigen el dibujo inmediato en reposo.
- `README.md`: la opción nueva.
- Mientras el usuario no escribe, el texto de Claude avanza a saltos de 0,2 s.
- El título de la sesión puede llegar hasta 0,2 s más tarde. El estado llega por los hooks y no cambia.
