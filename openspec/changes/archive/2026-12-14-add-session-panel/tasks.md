# Tasks

## 1. Spikes (resolver riesgos antes de construir)

- [x] 1.1 S1: capturar los payloads JSON reales de los eventos de hook con `claude` 2.1.346 y guardarlos anonimizados en `test/fixtures/hooks/`. Resultado: 10 fixtures; `PermissionRequest` (inmediato) e `Interrupt` (rechazo y Esc) incorporados a D4; `notification_type: "permission_prompt"` distingue el permiso. No se capturó `idle_prompt` (no cambia el estado). Verificación: fixtures en el repo y D4 reescrito con la tabla verificada.
- [x] 1.2 S2: confirmar si `--settings <json>` con hooks se suma a las otras fuentes o las reemplaza. Resultado: **se suma** (probado con un settings de proyecto como sustituto, sin tocar el global; coincide con la documentación). Verificación: resultado registrado en D3.
- [x] 1.3 S3: medir cuándo aparece `ai-title` en el transcript. Resultado: presente al `Stop` del primer turno; no cambió en el segundo (2 sesiones). Verificación: observación registrada en D6 con versión y fecha.

## 2. Esqueleto y entorno

- [x] 2.1 Crear la estructura del paquete (`claude-manager.el` con cabecera de paquete, `test/`, `Makefile` o `Eldev` con objetivos `test`, `lint` y `compile`) y un `manifest.scm` de Guix con Emacs, `claude-code.el`, `eat` y `transient`. Verificación: `make test` corre (0 tests) y `make compile` no da warnings.
- [x] 2.2 Walking skeleton: comando que lanza una sesión vía `claude-code.el` con `--session-id` y `--settings` (hook `Stop` → script `claude-manager-hook` → `emacsclient --no-wait --eval`) y muestra el evento con `message`. Verificación: prueba manual documentada en `README.md` (lanzar, enviar "hola", ver el mensaje); `~/.claude/settings.json` sin cambios, comprobado con `sha256sum` antes y después; confirmar que `--no-wait` no hace esperar a Claude.

## 3. Modelo de sesión y máquina de estados

- [x] 3.1 Modelo de sesión en memoria (id, dir, nombre manual, tags, estado, marca de tiempo del cambio de estado) y función pura de transición `(estado, evento) -> estado` según D4. Verificación: tests ERT con una tabla que cubre cada escenario de "Estado observable de cada sesión", incluidos eventos inesperados en cada estado.
- [x] 3.2 Validación del payload de hooks en la frontera (D5): campos requeridos, `session_id` registrado; los demás se descartan. Verificación: tests ERT con los fixtures de 1.1 y con payloads malformados (JSON inválido, campos ausentes, id desconocido) que se descartan sin errores.
- [x] 3.3 Orden por atención y desempate por antigüedad. Verificación: tests ERT de los escenarios de "Orden por atención".

## 4. Hospedaje y canal de eventos

- [x] 4.1 Interfaz de hospedaje (D1: `start`, `buffer`, `live-p`, `kill`, `on-exit`) y backend falso que reproduce eventos de fixtures. Verificación: suite de contrato ERT que pasa contra el backend falso (`kill` idempotente, `on-exit` llamado exactamente una vez, `buffer` nil tras morir).
- [x] 4.2 Script `claude-manager-hook` y generación del JSON de `--settings` con los eventos de D4. Verificación: test que pasa cada fixture por el script hacia un servidor de Emacs de prueba y comprueba que llega; con el servidor apagado el script sale con código 0, sin salida, en menos de 1 s.
- [x] 4.3 Backend `claude-code.el` (único archivo que nombra sus símbolos): `start` con `--session-id`/`--resume`, `--settings` y `--name`. Verificación: la suite de contrato de 4.1 pasa contra este backend con `claude-code-program` apuntando a un `claude` falso; un test comprueba que ningún otro archivo del paquete menciona `claude-code-`.
- [x] 4.4 Handler diferido (D5): actualizar estado y coalescer el redibujado en un timer. Verificación: test que envía 100 eventos seguidos y comprueba un solo redibujado agendado; medir el tiempo del handler y registrar el p99 (objetivo < 50 ms) con máquina y versión de Emacs.
- [x] 4.5 Transición de TERMINÓ a ESPERA al hacer visible el buffer (D4). Verificación: test ERT que muestra el buffer en una ventana y comprueba el cambio de estado.
- [x] 4.6 Aviso si el servidor de Emacs no está activo al crear la primera sesión. Verificación: test con el servidor apagado que comprueba el aviso.

## 5. Nombre y tags

- [x] 5.1 Tags automáticos con `project.el` (D7). Verificación: tests ERT de raíz, subcarpeta y sin proyecto, usando directorios temporales con `.git`.
- [x] 5.2 Nombre efectivo con prioridad manual > `ai-title` > directorio, y lectura perezosa del final del transcript (D6). Verificación: tests ERT con transcripts de fixture (con título, sin título, JSON roto, archivo ausente, título cambiado) y un test de que el nombre manual nunca se sobrescribe.

## 6. Persistencia

- [x] 6.1 Registro `.eld` versionado con escritura atómica y política de compatibilidad (D8). Verificación: tests ERT de ida y vuelta, de que las claves desconocidas se preservan, de que una versión desconocida o un archivo corrupto no se sobrescribe, y de que un proceso interrumpido entre la escritura y el `rename` deja intacto el archivo previo.
- [x] 6.2 Al arrancar, cargar el registro y marcar como MUERTA toda sesión sin proceso vivo. Verificación: test ERT del escenario "Reiniciar Emacs".

## 7. Panel

- [x] 7.1 Modo del panel con `tabulated-list-mode`: columnas de estado, nombre, tags y tiempo; orden por atención; cursor conservado por id al redibujar. Verificación: tests ERT que renderizan un conjunto de sesiones y comprueban el orden de filas y que el cursor sigue a la sesión cuando cambia de posición.
- [x] 7.2 Comandos y teclas (`RET`, `c`, `r`, `t`, `k`, `x`, `R`, `g`, `n`/`p`) con confirmación en `k` y `x`. Verificación: tests ERT por comando, incluido cancelar la confirmación.
- [x] 7.3 Menú `transient` en `?` con todos los comandos. Verificación: test que comprueba que cada comando de 7.2 aparece en el menú.
- [x] 7.4 Timer de 1 s para la columna de tiempo, activo solo con el panel visible. Verificación: test ERT que comprueba que el timer se cancela al ocultar el panel.
- [x] 7.5 Documentar instalación (Guix y `package-vc`), requisito del servidor de Emacs, teclas y limitaciones (solo sesiones lanzadas desde Emacs, `ai-title` como mejor esfuerzo) en `README.md`. Verificación: seguir el README en un Emacs limpio (`emacs -Q` más el manifest) y llegar al panel con una sesión viva.

## 8. Verificación integral

- [x] 8.1 Prueba manual con `claude` real y la suscripción: tres sesiones en dos proyectos; forzar un pedido de permiso, terminar un turno, matar un proceso, reiniciar Emacs y retomar. Comprobar cada escenario del spec y registrar el resultado (pasa/falla por escenario) en el PR. Verificación: checklist completo en la descripción del PR y `~/.claude/settings.json` sin cambios (`sha256sum`).
- [x] 8.2 Prueba de no bloqueo con cuatro sesiones trabajando a la vez mientras se edita otro buffer; registrar el p99 del handler medido en 4.2 bajo esa carga. Verificación: números registrados con máquina, versión de Emacs y método.
  - Resultado (2026-12-14, AMD Ryzen 7 PRO 4750U, 16 hilos, Linux 7.3.6, GNU Emacs 31.1 del manifest, commit c349bf2): dos corridas de 30 s; ~3500 eventos cada una. Handler `claude-manager-hook-receive`: p50 0,030/0,031 ms, p99 0,217/0,219 ms, máx 0,603/0,501 ms. Timer de "tecleo" de 10 ms en otro buffer: p50 10,0 ms, p99 10,8/10,6 ms, máx 34,6/29,4 ms.
  - Método: variante de T115 en `emacs --batch` (sin redisplay). Cuatro sesiones con el backend de prueba; un `sh` dispara en paralelo, cada ~20 ms, el `bin/claude-manager-hook` real (vía `emacsclient`) por sesión con los fixtures UserPromptSubmit, PreToolUse, PostToolUse y Stop. Duración de cada llamada medida con un advice `:around`. La edición se simula con un timer de 10 ms que inserta en otro buffer; se mide el intervalo real entre disparos. No se usó `claude` real.

## Workflow follow-up

- Archivar el cambio (`openspec archive add-session-panel`) cuando el revisor apruebe y se cumplan los requisitos de revisión del proyecto.
