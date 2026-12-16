# Proposal

## Why

Claude Code crea git worktrees en `<repo>/.claude/worktrees/` (con `claude --worktree`, `/batch` y los agentes con `isolation: worktree`). Esos worktrees se acumulan y ocupan disco: cada uno es una copia del árbol de trabajo, a menudo con `node_modules` o `target`. Hoy el panel no los muestra, así que el usuario no sabe cuántos hay ni cuánto ocupan hasta que revisa el disco a mano.

## What Changes

- Nueva columna `WT` en el panel. Muestra cuántos worktrees de Claude Code tiene el repo de la sesión y cuánto disco ocupan en total, por ejemplo `3 1.2G`.
- El dato es **por repo**: todas las sesiones de un mismo repo muestran el mismo valor. Se marca con `*` la sesión cuyo directorio es en sí uno de esos worktrees.
- Solo cuentan los worktrees registrados en git bajo `<repo>/.claude/worktrees/` que no están marcados como prunable. No cuentan ni el worktree principal ni los worktrees creados en otras rutas.
- El cálculo es asíncrono y se dispara tras `Stop`, `SubagentStop` y `SessionEnd`, con un intervalo mínimo de 60 s por repo, y también con el refresco manual `g`.
  - Tiene un timeout de 30 s. Si falla o se excede, se conserva el último valor marcado con `?`.
  - En sesiones remotas se ejecuta por ssh, sin TRAMP.
- Nuevo núcleo asíncrono para ejecutar comandos en el host remoto. La función síncrona actual (`claude-manager-remote--run`) pasa a ser un envoltorio sobre él, con el mismo contrato.
- Fuera de alcance:
  - Migrar a asíncronos los flujos interactivos (preflight, terminar la conversación huérfana, verificar la contraseña). Irá en un change aparte.
  - Atribuir los worktrees a la sesión exacta que los creó.

## Capabilities

### New Capabilities

Ninguna.

### Modified Capabilities

- `session-panel`:
  - la fila incluye la columna de worktrees;
  - nuevo requisito "Worktrees del repo", que fija qué se cuenta, cuándo se recalcula, el formato y el comportamiento ante fallos.
- `remote-sessions`:
  - el cálculo de worktrees de una sesión remota se hace en el host remoto sin I/O síncrona;
  - da el mismo resultado en hosts GNU y BSD/macOS.

## Impact

- `claude-manager-panel.el`: formato de la tabla (nueva columna `WT`, ancho 8) y entradas.
- Nuevo módulo o funciones para el cálculo de worktrees:
  - el script POSIX `sh`;
  - el parser de su salida;
  - la caché por (host, git-common-dir);
  - el intervalo mínimo y la cola de recálculo;
  - el formato del tamaño.
- `claude-manager-events.el`: los eventos `Stop`, `SubagentStop` y `SessionEnd` marcan el repo para recálculo.
- `claude-manager-remote.el`: nuevo `claude-manager-remote--run-async`; `claude-manager-remote--run` pasa a ser un envoltorio síncrono sobre él.
- `claude-manager-commands.el`: `claude-manager-refresh` (`g`) fuerza el recálculo.
- Dependencias externas, solo de mejor esfuerzo:
  - `git` y `du` en la máquina donde vive el repo;
  - si faltan, la columna queda vacía o con `?`;
  - no se añaden a las comprobaciones previas obligatorias.
- No cambia la configuración de Claude Code ni los hooks inyectados. No se usan los hooks `WorktreeCreate` ni `WorktreeRemove`.
