# Design

## Context

- `claude-manager-core--end-orphan` (`claude-manager-core.el:338`) arma un script `sh` que manda TERM al grupo, espera hasta 10 s con `kill -0` y sale con 1 si el grupo sigue vivo. Lo ejecuta `claude-manager-remote--run` con `claude-manager-remote--login-command`, que lo pasa a `/bin/sh -c` en el host.
- Comportamiento medido de `kill` con un grupo de procesos real:

  | forma | dash | bash |
  |---|---|---|
  | `kill -TERM -- -G` | error (rc 2) | ok |
  | `kill -TERM -G` | ok | ok |
  | `kill -0 -- -G` | error (rc 2) | ok |
  | `kill -0 -G` | ok | ok |
  | `kill -s TERM -G` | error | ok |

- En los tests, el stub de ssh corre los comandos en local con el `/bin/sh` de la máquina: bash en Guix, dash en el runner de Ubuntu.

## Goals / Non-Goals

**Goals:**
- Que terminar el huérfano funcione con dash y con bash.
- Que un test falle en local, y no solo en CI, si vuelve a aparecer una forma que dash no acepta.

**Non-Goals:**
- Revisar la portabilidad de todos los scripts remotos (el vigilante ya usa la forma portable; el preflight usa `pgrep -f`).
- Soportar shells que no sean POSIX como `/bin/sh`.

## Decisions

### D1. `kill -SIG -PGID` sin `--`

Es la forma más corta que funciona en dash y en bash, y coincide con la que ya usa el vigilante.

- Alternativa descartada: `pkill -TERM -g PGID` y `pgrep -g PGID`. También funcionan, pero añaden una dependencia del host (procps en Linux) sin ganar nada.
- Alternativa descartada: `kill -s TERM -- -PGID`. dash lo acepta, pero la forma `-s` con PID negativo sin `--` falla en dash, y es fácil romperla al editar.

### D2. El script sale de una función pura

`claude-manager-core--end-orphan-script (pgid)` devuelve el texto del script. `--end-orphan` la usa sin cambiar nada más.

Así un test puede ejecutar el script con `dash -c` y con `bash -c` contra un grupo real creado con `setsid`, y comprobar:
- que el grupo termina y el script sale con 0;
- que, si el grupo ignora TERM, el script sale con 1 (con el tiempo de espera reducido por el test, o aceptando los ~10 s si el test va como `:slow`).

### D3. `dash` en `manifest.scm`

El test busca `dash` con `executable-find`. Si no está, el test falla con un mensaje claro en vez de saltarse, para que no quede sin correr en silencio. En CI, `dash` ya existe en Ubuntu.

## Risks / Trade-offs

- [El vigilante de `--launch` u otro script remoto podría tener otra forma no portable.] → Fuera de alcance. El vigilante ya usa `kill -HUP -$g`, que funciona en dash; si aparece otro caso, se abre un cambio aparte.
- [macOS: su `/bin/sh` es bash en modo POSIX.] → La forma elegida funciona en bash; el host `mac` real sigue cubierto por la prueba manual con `CLAUDE_MANAGER_TEST_SSH_HOST`.
