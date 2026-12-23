# Proposal

## Why

En las sesiones a pantalla completa, Claude Code captura el ratón y avanza una sola línea por cada muesca de la rueda. Cada muesca obliga a Emacs PGTK a repintar la ventana entera, así que recorrer una conversación cuesta un repintado por línea y se siente lento.

Avanzar más líneas por muesca apenas cambia el coste. En un banco aislado (Emacs 31.1 PGTK, 3840×2160, 30 muescas a 30 Hz, dos ejecuciones por caso), enviar tres eventos de rueda por muesca, que mueve el triple de líneas, usó 1775-1850 ms de CPU de Emacs, frente a 1796-1841 ms con uno.

## What Changes

- Nueva opción de usuario `claude-manager-scroll-speed`: líneas que avanza Claude Code por cada muesca de la rueda, en sesiones locales y remotas.
- Su valor por defecto es 3. Las sesiones nuevas y retomadas avanzan 3 líneas por muesca en vez de 1.
- Con `nil`, claude-manager no fija nada y vale lo que el usuario tenga configurado en Claude Code.

Fuera de alcance:
- Agrupar las lecturas de la terminal o los eventos de rueda.
- Reducir el coste de cada repintado, que es de Emacs PGTK.

## Capabilities

### New Capabilities

### Modified Capabilities
- `session-terminal`: nuevo requisito "Velocidad de la rueda".

## Impact

- Código: `claude-manager-hooks.el`, que genera el JSON de `--settings` de todas las sesiones.
- Tests: `test/claude-manager-hooks-test.el` y los de sesión remota que correspondan.
- Docs: la opción en `README.md`.
- No se modifica `~/.claude/settings.json`, ni local ni remoto.
