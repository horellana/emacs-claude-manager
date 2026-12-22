# Proposal

## Why

Una sesión remota en el Mac se ve desordenada dentro de eat: hay líneas pisadas, colas de otras líneas y bloques repetidos. El `settings.json` del Mac no fija `tui`, así que `claude` usa su modo por defecto, que dibuja en línea sobre el scrollback. En local, `~/.claude/settings.json` tiene `"tui": "fullscreen"`: `claude` usa la pantalla alternativa (`\e[?1049h`) y se ve bien. Se descartaron las otras causas probables, midiendo sobre la sesión en vivo: el tamaño es 123×54 en eat y en el pty remoto, `TERM` es `xterm-256color` en los dos lados, `LANG` es `C.UTF-8` y la versión de Claude Code es la 2.1.353 en ambas máquinas.

Hoy el modo de dibujo de una sesión depende de la configuración global de cada máquina, que el paquete no puede tocar.

## What Changes

- Cada sesión que lanza o retoma el paquete, local o remota, recibe `"tui": "fullscreen"` en el JSON que ya se le pasa con `--settings`, junto a los hooks.
- Una opción nueva, `claude-manager-tui`, controla ese valor. Por defecto vale `"fullscreen"`. Con `nil`, el paquete no fija `tui` y manda la configuración del usuario en cada máquina.
- El requisito "Historial completo de la terminal" se reformula. En pantalla completa, la conversación se recorre con el scroll de Claude Code, no con el scrollback del buffer, así que el requisito solo exige que el buffer conserve lo que Claude Code escribió fuera de la pantalla alternativa.
- No se modifica `~/.claude/settings.json` en ninguna máquina.

## Capabilities

### New Capabilities

### Modified Capabilities
- `session-terminal`: nuevo requisito "Modo de dibujo de Claude Code fijado por sesión", y el requisito "Historial completo de la terminal" se ajusta al modo de pantalla completa.

## Impact

- Código: `claude-manager-hooks.el` (JSON de `--settings`, compartido por las sesiones locales y remotas) y la opción nueva.
- Tests: los que comprueban el JSON de `--settings`, locales y remotos.
- Docs: `README.md`, la opción nueva y cómo volver al modo en línea.
- Comportamiento visible: las sesiones remotas pasan a pantalla completa. En local no cambia nada para quien ya tenía `"tui": "fullscreen"` global, pero sí para quien no lo tenía.
