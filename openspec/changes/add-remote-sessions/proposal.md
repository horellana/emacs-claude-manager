# Proposal

## Why

Hoy el panel solo administra sesiones de `claude` que corren en la misma máquina que Emacs. El usuario necesita que algunas sesiones corran en otra máquina (su Mac, alias SSH `mac`) para usar lo que está instalado allí, sin dejar de verlas y operarlas desde el panel de su Emacs local, ordenadas por atención igual que las locales.

## What Changes

- Crear una sesión eligiendo un directorio TRAMP `/ssh:<host>:<ruta>` lanza `claude`, sin modificar, **en el host remoto**, dentro de una terminal del Emacs local, a través de `ssh`. Emacs sigue corriendo solo en la máquina local; en el remoto no hace falta Emacs.
- Los eventos de hooks de la sesión remota vuelven al Emacs local por un socket Unix reenviado con `ssh -R`, que es propio de cada lanzamiento. En el remoto, el script de hook entrega el evento con `nc -U`, no con `emacsclient`.
- Antes de crear o retomar una sesión remota se hace una comprobación previa en el host, con un tiempo límite. Comprueba que el host responde, que el directorio existe y que están los programas remotos (`claude`, `jq`, `base64`, `timeout` y `nc` con `-U`). Si algo falla, rechaza con un error que lo nombra, sin lanzar nada ni registrar la sesión.
- El título generado (`ai-title`) de una sesión remota se lee del transcript del remoto de forma asíncrona, como mejor esfuerzo, con el nombre del directorio como respaldo. Ni el handler de eventos ni el panel hacen I/O remota síncrona.
- La comprobación previa también verifica que `claude` tiene la sesión iniciada en el remoto. En macOS, las credenciales están en el llavero, que una sesión SSH solo puede usar tras `security unlock-keychain`. Si el llavero está bloqueado, Emacs pide la contraseña en el minibuffer, como lo hace TRAMP, sin que pase por argumentos, disco ni la terminal.
- Si la sesión termina porque se perdió la conexión SSH, el panel lo indica de forma distinta a una salida normal de `claude`. La sesión remota se puede retomar con `R`. Si su proceso anterior sigue vivo en el remoto, el sistema ofrece terminarlo antes de retomar.
- Terminar una sesión no deja procesos ni sockets en el remoto: un vigilante en el comando remoto termina la sesión cuando se cierra su conexión.
- Los tags de una sesión remota se calculan en el remoto, con la raíz del repositorio git como raíz de proyecto.
- El registro guarda la sesión remota con su directorio TRAMP en `:dir`. El formato del archivo no cambia: no hay claves nuevas ni cambio de versión.
- Nunca se modifica `~/.claude/settings.json`, ni el local ni el del remoto: los hooks siguen yendo por sesión con `--settings`, y el script viaja dentro del comando del hook, sin instalar nada en el remoto.

## Capabilities

### New Capabilities
- `remote-sessions`: lanzar, observar, terminar y retomar desde el panel local sesiones de Claude Code que corren en otro host por SSH. Incluye la comprobación previa en el remoto, el canal de eventos de vuelta, la lectura del título remoto, la caída de la conexión y la persistencia de la sesión remota.

### Modified Capabilities
<!-- Ninguna: los requisitos de `session-panel` (estados, orden, filas, nombre, persistencia, no bloqueo) se aplican sin cambios también a las sesiones remotas; lo propio de lo remoto vive en `remote-sessions`. -->

## Impact

- **Código:**
  - módulo nuevo `claude-manager-remote.el`: interpretar la ruta TRAMP, el quoting para la shell remota, la comprobación previa, la generación de los settings remotos y la lectura asíncrona del título;
  - `claude-manager-core.el`: elegir el camino local o remoto al crear y al retomar;
  - `claude-manager-hooks.el`: el comando del hook con el script incrustado;
  - `bin/claude-manager-hook`: la rama de entrega con `nc`;
  - `claude-manager-host-claude-code.el`: exponer el código de salida del proceso;
  - `claude-manager-panel.el`: mostrar la marca de conexión perdida.
- **Contrato de hospedaje:** se añade una operación para leer el código de salida. El resto no cambia, y el backend de `claude-code.el` se reutiliza lanzando `ssh` como programa.
- **Dependencias:**
  - local: `ssh` (OpenSSH);
  - remoto: `claude` con la sesión iniciada, `jq`, `base64`, `timeout`, `nc` con `-U` y una shell POSIX; en macOS, además, `security`.
- **Tests:**
  - un stub de `ssh` en `test/bin/`, que simula el remoto y el reenvío del socket;
  - el `claude-pipeline-stub` actual, usado como `claude` remoto;
  - opcionalmente, un test contra `ssh localhost` que no corre por defecto.
- **Fuera de alcance:** métodos TRAMP que no sean `/ssh:` (por ejemplo `sudo` o `docker`), rutas multi-hop, sesiones que sobrevivan a la caída de la conexión (tmux o dtach en el remoto) y que el remoto necesite Emacs.
