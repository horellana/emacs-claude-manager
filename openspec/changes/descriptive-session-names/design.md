# Design

## Context

Ver proposal.md (Why). Estado actual relevante:

- `claude-manager-naming-effective-name` ya da el orden nombre manual > título > directorio, y el panel lo usa.
- El título solo se actualiza en `Stop`/`StopFailure`: un timer idle lee el `ai-title` del transcript (local) o hace tail+grep por ssh (remoto) y lo aplica con `claude-manager-core--apply-transcript`, que ignora el título si la sesión tiene nombre manual.
- El buffer se nombra una vez en `claude-manager-host-eat--buffer-name` y no se renombra. Ningún código busca los buffers de sesión por nombre: todo pasa por el handle (`claude-manager-host-buffer`). `eat-exec` usa el nombre inicial como nombre de proceso, que nadie consulta después.
- Los backends implementan `cl-defgeneric`s de `claude-manager-host.el` (`start`, `buffer`, `live-p`, `kill`, `on-exit`, `exit-status`); hay un backend falso (`test/claude-manager-host-fake.el`) y un contrato común (`test/claude-manager-host-contract.el`).
- Observado en Claude Code 2.1.347: el título de terminal es `"<marca> <título>"`, con `✳` en reposo y un glifo giratorio (`◑`, `◐`…) mientras trabaja; el texto es el mismo `ai-title` del transcript, y llega igual en sesiones por ssh. eat lo guarda (`eat-term-title`) y llama al parámetro de terminal `set-title-function`, que eat deja en `ignore`.

## Goals / Non-Goals

**Goals:**
- Que el título llegue por un aviso del backend, no por sondeo, y sin E/S.
- Que el ruido del spinner no cueste nada: ni escrituras del registry ni redibujos ni renombres.
- Un único punto que decide el nombre del buffer a partir del nombre efectivo.

**Non-Goals:**
- Generar o refrescar títulos con un modelo (`claude -p`).
- Cambiar el formato del registry.
- Cambiar el título de terminal que ve el usuario dentro del buffer.

## Decisions

### 1. Nuevo genérico `claude-manager-host-on-title (handle fn)`

El backend llama a `(funcall fn title)` con el título crudo cada vez que la terminal lo cambia. En eat se instala con `(setf (eat-term-parameter eat-terminal 'set-title-function) …)` en cuanto existe el terminal (dentro de `eat-exec-hook`, donde ya se conecta el sentinel), y llama a los fns registrados. Un backend sin títulos no llama nunca.

- Alternativa: sondear `eat-term-title` desde un timer o desde el redibujo del panel. Descartada: retraso, trabajo periódico aunque nada cambie, y acoplaría core a eat.
- Alternativa: añadir un argumento a `host-start`. Descartada: `on-exit` ya establece el patrón de registrar callbacks sobre el handle.

### 2. Limpieza y filtro en naming, aplicación en core

`claude-manager-naming-clean-title` (puro): quita la marca inicial (un carácter no alfanumérico seguido de espacio), colapsa espacios y saltos de línea, y devuelve nil si queda vacío. core aplica el resultado por el mismo camino que el transcript: si es nil o igual a `session-title`, no hace nada; si no, guarda, programa el guardado del registry y el redibujo, y renombra el buffer.

El handler solo compara cadenas y, si cambió, actualiza el estado; el guardado y el redibujo ya están diferidos (`--schedule-save`, `events-schedule-redraw`). Cumple la restricción de no bloquear.

### 2b. Caracteres de control y bidi fuera del nombre

El título puede llegar de un host remoto y termina en el nombre del buffer. `clean-title` quita además los caracteres de control C0 y C1 y DEL (los espacios en blanco se colapsan a un espacio, no se quitan) y los de control bidi (U+202A–U+202E, U+2066–U+2069). `naming-buffer-name` aplica la misma limpieza al nombre manual. Validación en el borde con una lista positiva corta; la alternativa de solo colapsar espacios dejaba pasar secuencias de escape y textos que se ven distintos de lo que son.

### 2c. Entre terminal y transcript gana el último

Las dos fuentes escriben por el mismo camino y gana el último título que llega. En la práctica ambas traen el mismo texto (el `ai-title`), así que no hace falta estado por ejecución para dar prioridad a la terminal; la alternativa (ignorar el transcript tras un título de terminal) se descartó por eso.

### 3. El título se guarda aunque haya nombre manual

Hoy `--apply-transcript` descarta el título si hay nombre manual; así, borrar el nombre manual devuelve el nombre del directorio en vez del título (contradice el escenario "El usuario borra el nombre manual" cuando el título llegó después del rename). Se guarda siempre: el nombre efectivo ya da prioridad al manual, así que nada visible cambia mientras el manual exista. Aplica a ambas fuentes (terminal y transcript).

### 4. Nombre del buffer: una función y un punto de renombre

`claude-manager-naming-buffer-name (lugar name)` devuelve `*claude-manager:<lugar>*` si NAME es nil (nombre = directorio), o `*claude-manager:<lugar>* <NAME recortado>`, con el recorte en `claude-manager-buffer-name-max-length` (defcustom, 60) y `…` al final. `<lugar>` se sigue calculando como hoy (label del host o directorio); se guarda en el handle o se recalcula desde la sesión.

`claude-manager-core--sync-buffer-name (session)`: calcula el nombre deseado, y si difiere del actual del buffer vivo, `(rename-buffer (generate-new-buffer-name deseado buf-actual))`. `generate-new-buffer-name` con el buffer actual como IGNORE evita que el buffer choque consigo mismo y añade `<N>` si otro buffer ya tiene ese nombre. Se llama al aplicar un título nuevo, en `claude-manager-rename`, y al iniciar/retomar la sesión (para que un resume arranque ya con el título guardado).

- Alternativa: renombrar desde el backend. Descartada: el nombre depende del nombre manual, que es de core; `rename-buffer` funciona igual para cualquier backend.
- Comparar con el nombre deseado y no con un nombre "recordado" hace que un `rename-buffer` manual del usuario se sobrescriba en el siguiente cambio de nombre (escenario de la spec). Respetarlo exigiría detectar renombres manuales; no compensa ahora.

### 5. Tests sin eat real para la lógica, con eat real para el cableado

- Unidad: `clean-title` y `buffer-name` (marcas, vacíos, saltos, recorte, sin título).
- Backend falso: añadir una forma de emitir un título (`claude-manager-host-fake-emit-title`) y cubrir en core: nombre del panel, registry escrito una sola vez ante el spinner, renombre del buffer, manual > título, borrar manual, colisión con `<N>`.
- Contrato: `on-title` en `host-contract.el` para fake y eat.
- eat: el test existente de terminal (`host-eat-test`) con un programa que emite `ESC ] 0 ; ✳ título BEL` y comprueba que llega a `on-title`.

## Risks / Trade-offs

- [El formato del título de terminal es interno de Claude Code y puede cambiar (otra marca, prefijo "Claude", nada)] → La limpieza solo quita un carácter de marca seguido de espacio; si cambia, el peor caso es un nombre con un carácter extra o ningún título por terminal, y el `ai-title` del transcript sigue como respaldo. Tratarlo como mejor esfuerzo, igual que `ai-title`.
- [El spinner emite títulos varias veces por segundo] → Comparación de cadenas antes de cualquier efecto; un test cuenta las escrituras del registry.
- [Renombrar un buffer mientras el usuario lo tiene en `C-x b` o en ibuffer] → `rename-buffer` es inmediato y seguro con el proceso vivo; ibuffer se actualiza al refrescar.
- [Código o configuración del usuario que dependa del nombre fijo `*claude-manager:<lugar>*`, p. ej. `display-buffer-alist`] → El prefijo `*claude-manager:<lugar>*` se conserva al principio del nombre, así que una regexp de prefijo sigue funcionando; anotarlo en el README.
- [Antes del primer prompt Claude Code emite el título genérico "Claude Code", que se toma como título] → Aceptado tras la prueba manual: se corrige solo con el primer prompt y al retomar Claude Code emite el título de la conversación.
- [El título se congela tras el primer tema de la conversación] → Aceptado (fuera de alcance); el nombre manual (`r`) sigue disponible.

## Migration Plan

Sin migración: el registry ya guarda `:title`. Al actualizar, los buffers ya abiertos se renombran en el siguiente cambio de título o de nombre manual; los nuevos arrancan con el nombre completo. Rollback: revertir el change; los buffers vuelven a nombrarse como antes en la siguiente sesión.
