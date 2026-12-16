## MODIFIED Requirements

### Requirement: Emacs no se bloquea con sesiones remotas
Recibir eventos de sesiones remotas, leer su título, calcular sus worktrees y redibujar el panel MUST NOT hacer I/O síncrona con el host remoto.

#### Scenario: Host lento durante la lectura del título
- **GIVEN** una sesión remota cuyo host tarda varios segundos en responder
- **WHEN** Claude Code termina un turno y se lee su título
- **THEN** el usuario puede seguir editando en otro buffer sin pausas perceptibles

#### Scenario: Host lento durante el cálculo de worktrees
- **GIVEN** una sesión remota cuyo host tarda varios segundos en responder
- **WHEN** se calculan los worktrees de su repo
- **THEN** el usuario puede seguir editando en otro buffer sin pausas perceptibles

## ADDED Requirements

### Requirement: Worktrees de sesiones remotas
Los worktrees de una sesión remota SHALL calcularse en su host remoto, por SSH y sin abrir una conexión TRAMP, con las mismas reglas que los de una sesión local. El resultado MUST ser el mismo en hosts con herramientas GNU y en hosts BSD o macOS.

#### Scenario: Sesión en un host macOS
- **GIVEN** una sesión remota en un host macOS cuyo repo tiene dos worktrees en `.claude/worktrees/`
- **WHEN** se calculan sus worktrees
- **THEN** la fila muestra `2` seguido del tamaño total, sin abrir una conexión TRAMP

#### Scenario: Host inalcanzable
- **GIVEN** una sesión remota cuya fila muestra `1 80M` y cuyo host deja de responder
- **WHEN** se recalculan sus worktrees
- **THEN** la fila muestra `1 80M?` en un máximo de 30 segundos
