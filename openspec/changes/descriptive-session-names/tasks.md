# Tasks

## 1. Título y nombre de buffer (funciones puras)

- [x] 1.1 Añadir `claude-manager-naming-clean-title`: quita la marca de estado inicial (un carácter no alfanumérico seguido de espacio), colapsa espacios y saltos de línea, quita caracteres de control y bidi, y devuelve nil si queda vacío (D2, D2b). Se verifica con tests unitarios para `"✳ Fix parser"`, `"◑ Fix parser"`, `"✳ "`, `""`, un título sin marca y un título con saltos de línea.
- [x] 1.2 Añadir `claude-manager-naming-buffer-name` y el defcustom `claude-manager-buffer-name-max-length` (60): `*claude-manager:<lugar>*` sin nombre, `*claude-manager:<lugar>* <nombre>` con nombre, recortado con `…` y en una línea (D4). Se verifica con tests unitarios de los escenarios "Sesión local", "Sesión remota" y "Nombre largo o con saltos de línea", y de que el resultado no es un nombre que claude-code.el reconozca como propio.

## 2. Aviso de título del backend

- [x] 2.1 Añadir el genérico `claude-manager-host-on-title (handle fn)` en `claude-manager-host.el` y su implementación en el backend falso, con una forma de emitir un título desde los tests (D1). Se verifica con el contrato en `test/claude-manager-host-contract.el`: los fns registrados reciben cada título emitido, en orden, y un handle sin títulos no los llama.
- [x] 2.2 Implementar `on-title` en eat con `set-title-function`, instalado en `eat-exec-hook` (D1). Se verifica con un test de `claude-manager-host-eat-test.el` cuyo programa emite `ESC ] 0 ; ✳ Fix parser BEL` y comprueba que el fn recibe `"✳ Fix parser"`, y con el contrato común pasando para eat.

## 3. Nombre de la sesión y del buffer en core

- [x] 3.1 Conectar `on-title` al crear y al retomar una sesión: limpiar, ignorar nil o igual al título actual, y si cambia guardar `session-title`, programar el guardado del registry y el redibujo (D2, D3). El título se guarda aunque haya nombre manual, también desde el transcript. Se verifica con tests en el backend falso de los escenarios de session-panel "El título llega por la terminal antes del fin del turno", "Solo cambia la marca de estado" (el registry se escribe una sola vez), "Título de terminal vacío", "El usuario renombra la sesión" y "Título generado mientras había nombre manual", y del caso remoto con la sesión en `/ssh:mac:…`.
- [x] 3.2 Añadir `claude-manager-core--sync-buffer-name` y llamarlo al aplicar un título nuevo, en `claude-manager-rename` y al iniciar o retomar una sesión (D4). Se verifica con tests en el backend falso de los escenarios de session-terminal "El buffer sigue al título generado" (el proceso sigue vivo), "El buffer sigue al nombre manual", "Dos sesiones con el mismo nombre" y "El usuario renombró el buffer a mano", y de que un resume arranca con el título guardado en el nombre del buffer.
- [x] 3.3 Comprobar que nada lee `claude-manager-host-eat--buffer-name` fuera del arranque y que los tests existentes de nombre de buffer siguen en verde. Se verifica con `nice -n 20 make test` en verde y con `nice -n 20 make compile lint`.
- [x] 3.4 Documentar en el README el nombre de los buffers, que siguen al título de Claude Code y al nombre manual, que el título se fija al principio de la conversación, el defcustom del largo máximo y que una regexp sobre el prefijo `*claude-manager:<lugar>*` sigue sirviendo en `display-buffer-alist`. Se verifica revisando el diff.

## 4. Verificación integrada

- [x] 4.1 Regenerar las capturas con `docs/screenshots/render.el` bajo Xvfb y añadir una de `C-x b` o ibuffer con varias sesiones con título. Se verifica con las imágenes nuevas en `docs/screenshots/`.
- [x] 4.2 Prueba manual en el Emacs del usuario con una sesión local y una remota en `mac`: el buffer pasa a `*claude-manager:<lugar>* <título>` en cuanto Claude emite el título, no cambia mientras gira el spinner, `r` lo cambia y vaciar `r` lo devuelve al título. Se verifica anotando el resultado en esta tarea.
  - Resultado (2026-12-21, Claude Code 2.1.347 local y 2.1.353 en `mac`, daemon aparte con registry propio):
    - Local (`emacs-claude-manager`): el buffer pasó a `*claude-manager:emacs-claude-manager* Saludo en español` menos de 1 s después del prompt; 6 títulos recibidos (spinner `◐`/`◑`/`✳`) y solo 2 renombres, un guardado por título distinto. `r prueba-manual` renombró el buffer y vaciar `r` lo devolvió al título. Al matar y retomar, Claude Code emitió directamente el título de la conversación.
    - Remota (`/ssh:mac:/Users/hector/work/gw2`): el buffer pasó a `*claude-manager:mac:gw2* Despedida en español`; 14 títulos y un renombre por título distinto.
    - Limitación aceptada: una sesión nueva recibe el título genérico "Claude Code" antes del primer prompt, y se llama así hasta que Claude genera el título real.

## Workflow follow-up

- Archivar el change cuando el reviewer haya pasado y la prueba manual esté anotada.
