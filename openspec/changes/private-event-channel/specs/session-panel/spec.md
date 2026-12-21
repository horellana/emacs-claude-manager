# Spec Delta

## MODIFIED Requirements

### Requirement: Dependencias verificadas antes de lanzar
Antes de crear o retomar una sesión, el sistema SHALL comprobar que están disponibles todos los programas externos que necesita, incluido un `nc` que admita sockets Unix. Si falta alguno, MUST negarse con un error que nombre los que faltan, sin lanzar Claude Code ni registrar nada. El sistema MUST NOT necesitar `emacsclient` ni el servidor de Emacs.

#### Scenario: Falta un programa externo
- **GIVEN** que `jq` no está instalado
- **WHEN** el usuario crea una sesión
- **THEN** el sistema muestra un error que nombra `jq`
- **AND** no se lanza ningún proceso ni aparece ninguna fila nueva

#### Scenario: Retomar sin dependencias
- **GIVEN** una sesión MUERTA y que `nc` no está instalado
- **WHEN** el usuario la retoma
- **THEN** el sistema muestra un error que nombra `nc` y la sesión sigue MUERTA

#### Scenario: nc local sin soporte de sockets Unix
- **GIVEN** un `nc` local que no admite sockets Unix
- **WHEN** el usuario crea una sesión local
- **THEN** el sistema muestra un error que nombra `nc`
- **AND** no se lanza ningún proceso ni aparece ninguna fila nueva

#### Scenario: Sin emacsclient
- **GIVEN** que `emacsclient` no está instalado y el servidor de Emacs no está arrancado
- **WHEN** el usuario crea una sesión local
- **THEN** la sesión se lanza y sus estados se actualizan en el panel
- **AND** el servidor de Emacs sigue sin arrancar
