# Design

## Context

Las sesiones locales y remotas reciben un JSON de `--settings` que hoy solo tiene la clave `hooks`. Ese JSON se arma en un único punto, `claude-manager-hooks-settings-for-command`, que usan tanto `claude-manager-hooks-settings-json` (local) como `claude-manager-remote--settings` (remoto). Claude Code combina los ajustes de `--settings` con los de `~/.claude/settings.json`, y los de `--settings` tienen precedencia. La clave `tui` con valor `"fullscreen"` es la que usa hoy el `settings.json` local del usuario con la misma versión, 2.1.353.

## Goals / Non-Goals

**Goals:**
- Que el modo de dibujo de una sesión no dependa de la configuración global de la máquina donde corre.
- Una sola opción que valga para las sesiones locales y las remotas.

**Non-Goals:**
- Arreglar en eat el modo de dibujo en línea de Claude Code.
- Detectar qué modo tiene configurado cada máquina.

## Decisions

1. **Inyectar `tui` en el JSON común de `--settings`.** Se agrega en `claude-manager-hooks-settings-for-command`, de modo que local y remoto lo reciben por el mismo camino y un test del JSON cubre los dos. Alternativas descartadas: escribir `tui` en `~/.claude/settings.json` del remoto (lo prohíbe la restricción del proyecto y afecta a sesiones fuera de Emacs), o pasar una variable de entorno (no hay una documentada para el modo de dibujo).

2. **Opción `claude-manager-tui`: un string, o `nil` para no fijar el modo.** Por defecto vale `"fullscreen"`. El valor se pasa tal cual, sin validarlo contra una lista: los nombres de modo son de Claude Code y pueden cambiar entre versiones. Lo que el usuario escriba solo llega como un string JSON (con `json-serialize`, sin concatenar texto), así que no puede romper el JSON ni el resto de los ajustes. El tipo de la opción en `defcustom` limita los valores a un string o `nil`. Con `nil`, el JSON queda idéntico al de hoy: solo `hooks`.

3. **El mismo valor para local y remoto.** No se separa en dos opciones porque la causa del problema es eat, que dibuja las dos clases de sesión. Separarlas solo agregaría una combinación más sin una necesidad real a la vista.

4. **El valor se lee al armar el JSON**, es decir, al lanzar o retomar. Cambiar la opción no afecta a las sesiones vivas. Para que el cambio se note hay que relanzarlas.

## Risks / Trade-offs

- [Un `claude` remoto de una versión que no conozca `tui`] → Claude Code ignora las claves desconocidas de `settings`. Si no las ignorara, el usuario puede poner la opción en `nil`. Se verifica a mano contra el Mac (tarea 2.2).
- [En pantalla completa, el scrollback del buffer ya no contiene la conversación] → la conversación se recorre con el scroll de Claude Code. Así trabaja ya hoy el usuario en local, y el requisito de historial se ajusta en la spec.
- [Hyrum: alguien que dependía del modo en línea de su configuración global] → poner `claude-manager-tui` en `nil` restaura el comportamiento anterior. Se documenta en el README.

## Migration Plan

No hay datos que migrar. Las sesiones que ya están vivas siguen en su modo hasta que se relanzan o se retoman. Para revertir, basta con poner la opción en `nil` o revertir el commit.
