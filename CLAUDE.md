# CLAUDE.md

Paquete de Emacs que lista y administra sesiones de Claude Code lanzadas desde Emacs (sobre `claude-code.el`), ordenadas por cuánto necesitan la atención del usuario.

## Ramas

- Integration branch: dev
- Production branch: main

## Planificación

- El trabajo se planifica con OpenSpec (`openspec/`). Antes de implementar, revisar el cambio activo en `openspec/changes/`.
- Los artefactos de OpenSpec se escriben en español. Los títulos y descripciones de PR, en inglés.

## Restricciones del proyecto

- No modificar nunca la configuración global de Claude Code (`~/.claude/settings.json`). Los hooks se inyectan por sesión con `claude --settings`.
- Solo se gestionan sesiones lanzadas desde Emacs. Las sesiones de tmux u otras terminales quedan fuera de alcance.
- `claude` debe ejecutarse sin modificar, con la autenticación del usuario (suscripción). No usar el Agent SDK ni claves de API.
- Recibir eventos de hooks nunca debe bloquear Emacs: el handler solo actualiza el estado y difiere el trabajo con timers.
- La entrada `ai-title` del transcript es un formato interno de Claude Code: leerla solo como mejor esfuerzo y con un valor de respaldo.
