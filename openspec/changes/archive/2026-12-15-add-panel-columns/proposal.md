# Proposal

## Why

Hoy el panel solo dice *en qué estado* está cada sesión, no *qué está haciendo* ni *cuánto le queda*. Para decidir a qué sesión atender, el usuario tiene que abrir su buffer y averiguar qué herramienta está corriendo, si delegó trabajo a subagentes, si está cerca de compactar el contexto o en qué máquina corre.

## What Changes

- Nueva columna **Herramienta**: la última herramienta que Claude Code empezó a usar en el turno en curso (por ejemplo `Bash`, `Edit`). Queda vacía fuera de TRABAJANDO y NECESITA-PERMISO.
- Nueva columna **Subagentes**: cuántos subagentes de la sesión están corriendo ahora. Queda vacía cuando no hay ninguno.
- Nueva columna **Contexto**: el porcentaje de la ventana de contexto que ocupó el último turno terminado, leído del transcript como mejor esfuerzo. Muestra `—` si no se puede obtener.
- Nueva columna **Host**: `local`, o el nombre del host SSH en las sesiones remotas.
- Los hooks de cada sesión pasan a reportar también `SubagentStart` y `SubagentStop`. El payload reenviado a Emacs incluye además `tool_name` y `agent_id`.
- Herramienta, subagentes y contexto son estado en memoria: no se persisten en el registro, y tras reiniciar Emacs aparecen vacíos o en `—`.

## Capabilities

### New Capabilities

(ninguna)

### Modified Capabilities

- `session-panel`: la fila muestra cuatro datos más (herramienta, subagentes, contexto y host), y hay requisitos nuevos que definen de dónde sale cada uno y cuándo se vacía.

## Impact

- `bin/claude-manager-hook`: el filtro de `jq` reenvía `tool_name` y `agent_id`.
- `claude-manager-hooks.el`: se agregan los eventos `SubagentStart` y `SubagentStop`.
- `claude-manager-events.el` y `claude-manager-model.el`: el parseo del evento y los campos nuevos de la sesión, solo en memoria. El panel se redibuja también cuando cambian estos campos, no solo cuando cambia el estado.
- `claude-manager-naming.el`, `claude-manager-core.el` y `claude-manager-remote.el`: leer el uso de tokens del transcript junto con el título, en local y por SSH.
- `claude-manager-panel.el`: cuatro columnas nuevas en `tabulated-list-format`.
- El formato del registro persistido no cambia.
- Compatibilidad: Emacs debe aceptar payloads sin los campos nuevos, por ejemplo los de un hook lanzado antes de actualizar.
