# Tasks

## 1. Modo de dibujo en `--settings`

- [x] 1.1 Añadir la opción `claude-manager-tui` (string o `nil`, por defecto `"fullscreen"`) e incluir su valor como clave `tui` en el JSON común de `--settings`, sin `tui` cuando vale `nil` (diseño, decisiones 1 y 2). Verificar con tests unitarios que el JSON local y el remoto: (a) llevan `"tui":"fullscreen"` por defecto, junto a los mismos `hooks` de antes; (b) con `nil` no tienen la clave `tui` y sus `hooks` no cambian; (c) con un valor que tiene comillas y barras invertidas producen un JSON válido, cuyo `tui` es exactamente ese string. Los tests existentes de `--settings` y de la tubería remota siguen en verde.
- [x] 1.2 Documentar en `README.md` la opción `claude-manager-tui`: qué hace, por qué viene en pantalla completa (el modo en línea se desordena en eat) y cómo volver al modo de cada máquina con `nil`. Verificar que el nombre y el valor por defecto coinciden con los del código.

## 2. Verificación integrada

- [x] 2.1 Ejecutar `make test` completo y `make lint`. Verificar que no hay fallos nuevos.
- [ ] 2.2 Prueba manual contra el Mac: retomar una sesión remota en Emacs con la opción por defecto. Verificar que Claude Code dibuja en pantalla completa, que no se desordena tras varios turnos y que el scroll de la conversación responde, y que `~/.claude/settings.json` del Mac no cambió. Hacer lo mismo con la opción en `nil` y comprobar que el JSON de `--settings` no lleva `tui`.
