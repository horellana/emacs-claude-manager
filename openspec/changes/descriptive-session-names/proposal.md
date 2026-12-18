# Proposal

## Why

Los buffers de las sesiones se llaman `*claude-manager:<lugar>*` con sufijos `<2>`, `<3>`…, así que en `C-x b` o ibuffer no se sabe en qué está cada una (hoy hay tres `*claude-manager:mac:synapse-platform*` indistinguibles). El panel ya muestra un nombre automático, pero solo lo actualiza al leer el transcript en cada `Stop`, y el buffer nunca cambia de nombre.

Claude Code ya manda el título de la conversación como título de terminal, y eat lo recibe, también por ssh. Es una fuente gratuita, inmediata y sin E/S extra que hoy se ignora.

## What Changes

- El título de terminal que Claude Code emite pasa a ser una fuente del título generado de la sesión, sin el glifo de estado inicial (`✳`, `◑`…). Llega en cuanto Claude Code lo emite, sin esperar al `Stop`, en sesiones locales y remotas.
- La lectura del `ai-title` del transcript se mantiene como respaldo (por ejemplo, para sesiones retomadas antes de que la terminal emita un título).
- Un título vacío o igual al anterior no cambia nada: no se escribe el registry ni se redibuja el panel ni se renombra el buffer.
- El buffer de la sesión sigue al nombre de la sesión: `*claude-manager:<lugar>* <nombre>` cuando hay nombre manual o título; `*claude-manager:<lugar>*` cuando el nombre es solo el del directorio. Se renombra cuando cambia el nombre (título nuevo, `r`, o borrar el nombre manual). El nombre se recorta a un largo máximo y sin saltos de línea.
- El nombre manual sigue ganando siempre.
- Fuera de alcance: regenerar el nombre con Claude (`claude -p`) cuando la conversación cambia de tema. El título de Claude Code se fija al principio de la conversación y este change no lo refresca; queda como posible change futuro encima de este.

## Capabilities

### New Capabilities

(ninguna)

### Modified Capabilities

- `session-terminal`: el requisito "Nombre del buffer de una sesión" pasa a incluir el nombre de la sesión y a seguirlo cuando cambia.
- `session-panel`: el requisito "Nombre automático con prioridad del nombre manual" pasa a tomar el título también del título de terminal, actualizado mientras la sesión está viva.

## Impact

- `claude-manager-host.el`: nueva función genérica para recibir los cambios de título de la terminal de una sesión.
- `claude-manager-host-eat.el`: implementación con `set-title-function` de eat; nombre inicial del buffer.
- `claude-manager-core.el`: aplicar el título recibido (mismo camino que `--apply-transcript`), renombrar el buffer cuando cambia el nombre efectivo, también desde `claude-manager-rename`.
- `claude-manager-naming.el`: limpieza del título (glifo, espacios, saltos de línea, largo) y nombre del buffer.
- Tests: terminal falsa que emite títulos, sin red ni `claude`. README y captura de `C-x b`/ibuffer para el PR.
- Sin dependencias nuevas; sin cambios en el registry (el campo `:title` ya se persiste).
