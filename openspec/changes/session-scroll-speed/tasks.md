# Tasks

## 1. Opción y ajuste por sesión

- [ ] 1.1 Añadir la opción `claude-manager-scroll-speed` (3 por defecto) e incluir `env.CLAUDE_CODE_SCROLL_SPEED` en el JSON de `--settings`. Verificar con tests: valor por defecto, valor elegido, `nil` y valores no válidos sin clave `env`, sesión remota, retomar con el valor actual, y los hooks sin cambios. `nice -n 20 make` pasa completo.
- [ ] 1.2 Documentar la opción en `README.md`: qué hace, valor por defecto, que se aplica al crear o retomar, y que `nil` respeta la configuración propia de Claude Code. Verificar que el ejemplo `setopt` del README se evalúa sin error.

## 2. Comprobación con Claude Code real

- [ ] 2.1 Prueba manual: en una sesión local nueva y en una remota, una muesca de la rueda avanza 3 líneas; con la opción en `nil`, avanza 1 si el usuario no tiene otra velocidad configurada. Anotar el resultado en esta tarea.
