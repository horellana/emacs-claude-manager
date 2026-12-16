# Design

## Context

- Las columnas actuales se alimentan de dos fuentes:
  - eventos de hooks: Herr. y Sub;
  - lecturas de mejor esfuerzo disparadas por `Stop`: Ctx, que en remoto se lee por ssh sin TRAMP.
- El estado en memoria de cada sesión vive en el struct `claude-manager-session` (`tool`, `subagents`, `context`), en `claude-manager-model.el`.
- `claude-manager-remote--run` (`claude-manager-remote.el`) ejecuta un comando por ssh (`BatchMode=yes`, `ConnectTimeout`), pero **espera de forma síncrona** con un bucle `accept-process-output`, de hasta 10 s.
  - Lo usan el preflight, `--verify-password` y `claude-manager-core--end-orphan`, los tres dentro de comandos interactivos.
  - No sirve para trabajo disparado por eventos.
- `claude-manager-remote--login-command` envuelve un script `sh` para ejecutarlo con el PATH de login del host remoto.
- Claude Code (2.1.347) crea sus worktrees en `<repo>/.claude/worktrees/`.

Las reglas de qué se cuenta y cuándo están en `specs/session-panel/spec.md` y `specs/remote-sessions/spec.md`.

## Goals / Non-Goals

**Goals:**
- Un único camino de ejecución asíncrono, el mismo para local y remoto, para el cálculo de worktrees.
- El handler de eventos solo marca repos y programa trabajo. Ningún `du` ni ssh corre dentro del handler.
- Un núcleo asíncrono de ssh sobre el que se reimplementa el `--run` síncrono, sin cambiar su contrato.

**Non-Goals:**
- Migrar el preflight, `end-orphan` y la verificación de la contraseña a callbacks. Irá en otro change.
- Persistir el valor de `WT` entre reinicios de Emacs. Es estado en memoria, igual que Ctx.
- Vigilar el sistema de archivos (inotify o fswatch).

## Decisions

### D1. Pull con un script, no hooks `WorktreeCreate`/`WorktreeRemove`
En Claude Code, `WorktreeCreate` y `WorktreeRemove` **reemplazan** la creación y el borrado de worktrees: el hook debe crear el worktree e imprimir su ruta. Inyectarlos por `--settings` nos haría responsables de `git worktree add` en cada sesión, lo que rompe "`claude` sin modificar".

**Alternativas descartadas:**
- **Leer `tool_response` de `PostToolUse` para `EnterWorktree` o `Agent`.** Es un formato interno, exige ampliar el filtro jq del hook y no sobrevive a `--resume` ni a los borrados hechos fuera de Claude.
- **Elegido: consultar git.** Se pregunta a git por los worktrees existentes cada vez que hace falta.

### D2. Un script POSIX `sh` idéntico en local y en remoto
Una constante con un script que recibe `dir` y escribe líneas con prefijo:

```
cd "$dir" 2>/dev/null || exit 3
command -v git >/dev/null 2>&1 || exit 4
git rev-parse --is-inside-work-tree >/dev/null 2>&1 || { echo NOREPO; exit 0; }
common=$(git rev-parse --path-format=absolute --git-common-dir 2>/dev/null) || exit 5
# repo principal = directorio padre de $common cuando termina en /.git
git worktree list --porcelain  -> se filtran en sh los bloques cuya ruta empieza por
                                  "$top/.claude/worktrees/" y que no tienen linea "prunable"
du -sk -- w1 w2 ...            -> UNA invocacion (los hardlinks entre worktrees cuentan una vez)
salida:
COMMON <ruta absoluta del git-common-dir>
WT <kb> <ruta>              (una por worktree)
INSIDE <ruta del worktree que contiene $dir, si lo hay>
NOREPO                      (el dir no esta en un repo git: celda vacia, no es un fallo)
```

Con el argumento `resolve`, el script solo escribe `COMMON` (o `NOREPO`) y no ejecuta `du`. Ver D4.

- En local se ejecuta con `sh -c`. En remoto se envuelve con `claude-manager-remote--login-command` y se lanza por ssh.
- `du -sk` y `git worktree list --porcelain` dan la misma salida en GNU y en BSD/macOS. No se usan `-b`, `--apparent-size`, `-h` ni `realpath`.
- La marca `*` no sale de `INSIDE`, porque el cálculo se lanza una sola vez por repo desde el directorio de una sola sesión. Se obtiene comparando el directorio de cada sesión con las rutas `WT` contadas: el directorio es igual a una de ellas o está dentro. En local se compara tras `file-truename`. `INSIDE` queda como dato de diagnóstico.

**Alternativa descartada:** listar `.claude/worktrees/` con `ls`. Contaría directorios huérfanos que git ya no reconoce y no detectaría los prunable.

**Pendiente de verificar en las pruebas:** el formato `du -sk` de una sola invocación en macOS. Si BSD `du` devuelve las rutas con otra normalización, se emparejan por orden y no por nombre.

**Requisito de versión:** `--path-format=absolute` exige git ≥ 2.31. Si `rev-parse` falla, el script termina con código 5, que se muestra como `?`. No se intenta una alternativa para gits antiguos.

### D3. Núcleo asíncrono `claude-manager-remote--run-async`
`(claude-manager-remote--run-async REMOTE COMMAND INPUT TIMEOUT CALLBACK)`:
- Hace `make-process` con un sentinel y un timer de timeout.
- Llama a `CALLBACK` exactamente una vez, con `(EXIT STDOUT STDERR)`. `EXIT` es nil si hubo timeout, y en ese caso se mata el proceso.
- Con `REMOTE` nil ejecuta `COMMAND` localmente con `sh -c`, así local y remoto comparten el mismo código.
- Devuelve el proceso, para poder cancelarlo.

`claude-manager-remote--run` pasa a ser un envoltorio que llama a `--run-async` y espera con `accept-process-output` hasta que el callback se ejecute. Conserva su firma, su valor de retorno y el uso de `claude-manager-remote--preflight-timeout`, que `--end-orphan` rebinde a 15 s. Los tests existentes del preflight, `end-orphan` y la contraseña protegen ese contrato sin modificarlos.

**Alternativas descartadas:**
- **Una función asíncrona aparte, dejando `--run` como está.** Habría dos implementaciones de ssh que mantener.
- **Migrar ya a los llamadores.** Fuera de alcance, ver Non-Goals.

### D4. Caché y clave del repo
- **Clave de host:** `local`, o `(user host port)` del plist remoto.
- **Clave de repo:** `(host . git-common-dir)`, que se conoce tras el primer cálculo, por la línea `COMMON`.
- **Tablas en memoria:**
  - `dir-key`: `(host . dir de sesión)` → clave de repo;
  - `repo-state`: clave de repo → `(:count :kb :inside-paths :failed :running :dirty :last-run)`.
- **Mientras no se conoce la clave de repo** de un directorio, primero se resuelve con una llamada barata (el script con `resolve`, sin `du`), y solo después se programa el cálculo bajo la clave de repo. Así nunca hay dos cálculos simultáneos del mismo repo, ni siquiera la primera vez. Costo: un proceso, o un ssh, extra la primera vez por directorio.
  - La resolución por `(host . dir)` tampoco se duplica: los eventos que llegan mientras se resuelve solo marcan el directorio como pendiente.
  - Si la resolución falla, la celda muestra `?`. Con `NOREPO`, el directorio queda resuelto como "sin repo", la celda queda vacía y no se vuelve a calcular hasta un `g`.
- **La fila consulta** su clave de repo. La marca `*` sale de comparar el directorio de la sesión con las rutas `WT` contadas (ver D2), no de `inside-paths`.

### D5. Disparo, intervalo y concurrencia
```
evento Stop/SubagentStop/SessionEnd de la sesion S (repo R)
  -> mark-dirty R                 (O(1), en el handler)
  -> run-at-time 0 -> scheduler   (diferido; el handler retorna)

scheduler(R):
  running?          -> dirty=t, salir (se relanza al terminar)
  now-last < 60 s   -> timer unico para last+60, salir
  si no             -> running=t, dirty=nil, last=now, --run-async ... 30 s

callback(R):
  ok     -> actualizar count/kb/inside, failed=nil
  error  -> failed=t (conserva count/kb)
  running=nil; redibujar panel; si dirty -> scheduler(R)
```

- `g` (`claude-manager-refresh`) llama al scheduler con `force`, que se salta el intervalo, pero no la regla de un cálculo a la vez por repo.
- Para no recalcular el mismo repo dos veces, el refresco reúne las claves de las sesiones vivas sin repetirlas.
- Las sesiones MUERTAS no disparan el cálculo y su celda queda vacía.
- **Alternativa descartada:** un timer periódico mientras el panel está visible. Gasta `du` y ssh sin cambios reales.

### D6. Formato
- `<n> <tamaño>` en base 1024 (`K`, `M`, `G`, `T`):
  - un decimal por debajo de 10 (`1.2G`), entero desde 10 (`340M`);
  - se redondea primero y después se eligen el formato y la unidad: 10239K da `10M` y 1048575K da `1.0G`;
  - más `*` si la sesión está dentro de un worktree, y más `?` si el último cálculo falló.
- `…` si hay un cálculo en curso y no hay valor previo.
- Celda vacía si `n = 0` (sin fallo), si el directorio no está en un repo git, si la sesión está MUERTA o si nunca se ha calculado.
- Un fallo con 0 worktrees conocidos, o sin valor previo, muestra `?`: un fallo siempre se ve.
- La columna se llama `WT`, mide 8 y va después de Ctx y antes de Host.

El formateo es una función pura, probada con tabla de casos.

### D7. Sin dependencias obligatorias nuevas
`git` y `du` no se añaden al preflight ni a las comprobaciones locales de dependencias. Si faltan, el script sale con código distinto de 0 y se muestra `?`.

## Risks / Trade-offs

- **[`du` caro en repos enormes]**
  - Mitigaciones: el timeout de 30 s, un solo cálculo por repo y el intervalo de 60 s. En el peor caso se ve `?` y no hay más intentos hasta el siguiente evento.
- **[Doble conteo visual]**
  - Dos sesiones del mismo repo muestran el mismo tamaño y sumarlas da el doble. El spec acepta este comportamiento, y el encabezado y el README lo explican.
- **[Atribución aproximada]**
  - La columna dice "del repo", no "de la sesión". La marca `*` es la única atribución.
- **[Envoltorio síncrono sobre núcleo asíncrono]**
  - Que `--run` espere con `accept-process-output` puede ejecutar otros filtros o timers durante la espera. Es el mismo comportamiento que hoy, porque el bucle actual ya hace eso.
- **[Proceso huérfano al cerrar Emacs]**
  - Los procesos se crean con `:noquery t`, como hoy. El timeout mata el proceso local.
  - **Sin verificar:** que el `du` remoto muera al cortarse ssh. Sin tty, sshd no siempre envía señales al comando remoto, así que un `du` puede seguir corriendo en el host hasta terminar. El costo es acotado (lo limitan el intervalo y la regla de un cálculo por repo), y la prueba manual 5.2 lo observa.
  - El soporte de macOS (BSD `du` y `git`) se verifica solo con la prueba manual 5.2, no con tests automáticos.
- **[Rutas con espacios o saltos de línea]**
  - El script cita todo. Las líneas `WT` llevan la ruta al final y se parsean con `<kb>` como primer campo. Una ruta de worktree con salto de línea se descarta.

## Migration Plan

- No hay datos persistidos nuevos.
- El rollback consiste en revertir el commit: la columna desaparece y `--run` vuelve a su implementación anterior con el mismo contrato.
