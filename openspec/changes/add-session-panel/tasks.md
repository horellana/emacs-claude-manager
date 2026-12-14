# Tasks

## 1. Spikes (resolver riesgos antes de construir)

- [ ] 1.1 S1: capturar los payloads JSON reales de `UserPromptSubmit`, `PreToolUse`, `Notification` (permiso e inactividad), `Stop` y `SessionEnd` con `claude` 2.1.346. Guardar ejemplos anonimizados en `test/fixtures/hooks/` y anotar en `design.md` qué campo distingue un pedido de permiso de la inactividad (o confirmar el plan B de D4). Verificación: un fixture por cada evento y D4 actualizado.
- [ ] 1.2 S2: confirmar si `--settings <json>` con hooks se **suma** a los hooks de `~/.claude/settings.json` o los **reemplaza**. Prueba: un hook global que escribe en el archivo A y otro inyectado que escribe en B; ver cuáles se ejecutan. Anotar el resultado en D3. Verificación: resultado registrado y, si reemplaza, D3 vuelto a decidir con el usuario antes de seguir.
- [ ] 1.3 S3: medir cuándo aparece la primera entrada `ai-title` en el transcript (tras cuántos turnos) y si cambia después. Anotar en D6. Verificación: observación registrada con versión de `claude` y fecha.

## 2. Esqueleto y entorno

- [ ] 2.1 Crear la estructura del paquete (`claude-manager.el` con cabecera de paquete, `test/`, `Makefile` o `Eldev` con objetivos `test`, `lint` y `compile`) y un `manifest.scm` de Guix con Emacs, `claude-code.el`, `eat` y `transient`. Verificación: `make test` corre (0 tests) y `make compile` no da warnings.
- [ ] 2.2 Walking skeleton: comando que lanza una sesión vía `claude-code.el` con `--session-id` y `--settings`, recibe un evento `Stop` real y lo muestra con `message`. Verificación: prueba manual documentada en `README.md` (lanzar, enviar "hola", ver el mensaje); sin cambios en `~/.claude/settings.json`, comprobado con `sha256sum` antes y después.

## 3. Modelo de sesión y máquina de estados

- [ ] 3.1 Modelo de sesión en memoria (id, dir, nombre manual, tags, estado, marca de tiempo del cambio de estado) y función pura de transición `(estado, evento) -> estado` según D4. Verificación: tests ERT con una tabla que cubre cada escenario de "Estado observable de cada sesión", incluidos eventos inesperados en cada estado.
- [ ] 3.2 Validación del payload de hooks en la frontera (D5): campos requeridos, `session_id` registrado; los demás se descartan. Verificación: tests ERT con los fixtures de 1.1 y con payloads malformados (JSON inválido, campos ausentes, id desconocido) que se descartan sin errores.
- [ ] 3.3 Orden por atención y desempate por antigüedad. Verificación: tests ERT de los escenarios de "Orden por atención".

## 4. Integración con claude-code.el

- [ ] 4.1 Módulo adaptador único: lanzar o retomar con `--session-id`, `--settings`, `--name` y `--resume`; generar el JSON de hooks por sesión; suscribirse a `claude-code-event-hook`; sentinel del proceso para MUERTA. Verificación: test de integración que lanza un `claude` falso (script que emite los eventos de los fixtures vía el wrapper) y comprueba la secuencia de estados.
- [ ] 4.2 Handler diferido (D5): actualizar estado y coalescer el redibujado en un timer. Verificación: test que envía 100 eventos seguidos y comprueba un solo redibujado agendado; medir el tiempo del handler y registrar el p99 (objetivo < 50 ms) con máquina y versión de Emacs.
- [ ] 4.3 Transición de TERMINÓ a ESPERA al hacer visible el buffer (D4). Verificación: test ERT que muestra el buffer en una ventana y comprueba el cambio de estado.
- [ ] 4.4 Aviso si el servidor de Emacs no está activo al crear la primera sesión. Verificación: test con el servidor apagado que comprueba el aviso.

## 5. Nombre y tags

- [ ] 5.1 Tags automáticos con `project.el` (D7). Verificación: tests ERT de raíz, subcarpeta y sin proyecto, usando directorios temporales con `.git`.
- [ ] 5.2 Nombre efectivo con prioridad manual > `ai-title` > directorio, y lectura perezosa del final del transcript (D6). Verificación: tests ERT con transcripts de fixture (con título, sin título, JSON roto, archivo ausente, título cambiado) y un test de que el nombre manual nunca se sobrescribe.

## 6. Persistencia

- [ ] 6.1 Registro `.eld` versionado con escritura atómica y política de compatibilidad (D8). Verificación: tests ERT de ida y vuelta, de que las claves desconocidas se preservan, de que una versión desconocida o un archivo corrupto no se sobrescribe, y de que un proceso interrumpido entre la escritura y el `rename` deja intacto el archivo previo.
- [ ] 6.2 Al arrancar, cargar el registro y marcar como MUERTA toda sesión sin proceso vivo. Verificación: test ERT del escenario "Reiniciar Emacs".

## 7. Panel

- [ ] 7.1 Modo del panel con `tabulated-list-mode`: columnas de estado, nombre, tags y tiempo; orden por atención; cursor conservado por id al redibujar. Verificación: tests ERT que renderizan un conjunto de sesiones y comprueban el orden de filas y que el cursor sigue a la sesión cuando cambia de posición.
- [ ] 7.2 Comandos y teclas (`RET`, `c`, `r`, `t`, `k`, `x`, `R`, `g`, `n`/`p`) con confirmación en `k` y `x`. Verificación: tests ERT por comando, incluido cancelar la confirmación.
- [ ] 7.3 Menú `transient` en `?` con todos los comandos. Verificación: test que comprueba que cada comando de 7.2 aparece en el menú.
- [ ] 7.4 Timer de 1 s para la columna de tiempo, activo solo con el panel visible. Verificación: test ERT que comprueba que el timer se cancela al ocultar el panel.
- [ ] 7.5 Documentar instalación (Guix y `package-vc`), requisito del servidor de Emacs, teclas y limitaciones (solo sesiones lanzadas desde Emacs, `ai-title` como mejor esfuerzo) en `README.md`. Verificación: seguir el README en un Emacs limpio (`emacs -Q` más el manifest) y llegar al panel con una sesión viva.

## 8. Verificación integral

- [ ] 8.1 Prueba manual con `claude` real y la suscripción: tres sesiones en dos proyectos; forzar un pedido de permiso, terminar un turno, matar un proceso, reiniciar Emacs y retomar. Comprobar cada escenario del spec y registrar el resultado (pasa/falla por escenario) en el PR. Verificación: checklist completo en la descripción del PR y `~/.claude/settings.json` sin cambios (`sha256sum`).
- [ ] 8.2 Prueba de no bloqueo con cuatro sesiones trabajando a la vez mientras se edita otro buffer; registrar el p99 del handler medido en 4.2 bajo esa carga. Verificación: números registrados con máquina, versión de Emacs y método.

## Workflow follow-up

- Archivar el cambio (`openspec archive add-session-panel`) cuando el revisor apruebe y se cumplan los requisitos de revisión del proyecto.
