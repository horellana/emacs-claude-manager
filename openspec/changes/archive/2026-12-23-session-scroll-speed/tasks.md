# Tasks

## 1. Opción y ajuste por sesión

- [x] 1.1 Añadir la opción `claude-manager-scroll-speed` (3 por defecto) e incluir `env.CLAUDE_CODE_SCROLL_SPEED` en el JSON de `--settings`. Verificar con tests: valor por defecto, valor elegido, `nil` y valores no válidos sin clave `env`, sesión remota, retomar con el valor actual, y los hooks sin cambios. `nice -n 20 make` pasa completo.
- [x] 1.2 Documentar la opción en `README.md`: qué hace, valor por defecto, que se aplica al crear o retomar, y que `nil` respeta la configuración propia de Claude Code. Verificar que el ejemplo `setopt` del README se evalúa sin error.

## 2. Comprobación con Claude Code real

- [x] 2.1 Prueba manual: en una sesión local nueva y en una remota, una muesca de la rueda avanza 3 líneas; con la opción en `nil`, avanza 1 si el usuario no tiene otra velocidad configurada. Anotar el resultado en esta tarea.
  Resultado (2026-12-22, Claude Code 2.1.355 en local): el usuario confirmó con su ratón que funciona en una sesión local y en una del Mac. Medido aparte en local, con eventos de rueda enviados al terminal y el JSON que genera el código: 3 líneas por evento con el valor por defecto y 1 con `nil`. El caso `nil` no se probó en el Mac.
