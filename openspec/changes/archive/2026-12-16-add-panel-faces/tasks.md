# Tasks

## 1. Faces y opciones (D1, D5)

- [x] 1.1 Definir el grupo `claude-manager-faces` y los faces de la tabla de D1, cada uno con `:inherit` de un face estándar y sin `:foreground` ni `:background`. Verificar con un test ERT que recorre todos los faces del grupo (`custom-group-members`): cada uno tiene herencia y ninguno fija colores en su spec por defecto.
- [x] 1.2 Definir `claude-manager-panel-context-thresholds` `(70 . 90)` y `claude-manager-panel-attention-delay` 300, con `:type` que valida. Verificar con un test que los valores por defecto son esos y que `customize-group` muestra ambos en el grupo `claude-manager`.
- [x] 1.3 Documentar en el README la sección "Colores": cómo personalizar con `M-x customize-group RET claude-manager-faces`, la lista de faces y los dos umbrales. Verificar que los nombres del README coinciden con los `defface` y `defcustom`.

## 2. Reglas de face por celda (D3)

- [x] 2.1 Implementar la función pura que devuelve el face de cada columna para una sesión y una hora. Verificar con tests unitarios por escenario de la spec:
  - cada estado usa su face (PERMISO, TERMINÓ, TRABAJANDO, ESPERA, MUERTA, MUERTA (conexión));
  - el nombre va con `name-attention` solo en PERMISO y TERMINÓ;
  - una fila MUERTA lleva `dead-row` en todas las celdas, salvo el estado de una MUERTA (conexión);
  - Herr. usa `tool`, o `tool-permission` en PERMISO;
  - Host `local`, remoto y `?`;
  - `—`, `…` y celdas vacías usan `empty`.
- [x] 2.2 Implementar los umbrales de Ctx y la espera prolongada de Tiempo. Verificar con tests en los bordes, usando el reloj inyectable:
  - Ctx 69/70/89/90 con los umbrales por defecto, y 60 con umbrales `(50 . 80)`;
  - Tiempo en PERMISO a los 299/300 s, en TERMINÓ a los 300 s y en TRABAJANDO a los 1200 s;
  - un cambio del `defcustom` se aplica en el siguiente cálculo sin recargar.

## 3. Panel (D2, D4, D6)

- [x] 3.1 Aplicar los faces en `claude-manager-panel--entries` con `propertize` y la propiedad `face`. Verificar con tests que, para un registro con sesiones en cada estado, `get-text-property 0 'face` de cada celda coincide con la regla.
- [x] 3.2 Aplicar los faces por partes en la celda WT: valor, `*` en `worktree-inside`, `?` en `unknown` y `…` en `empty`. Verificar con tests sobre `2 625M`, `2 625M*`, `2 625M?`, `2 625M*?`, `?`, `…` y vacío, mirando el face en la posición de cada marca.
- [x] 3.3 Agregar los `help-echo` de Estado, Ctx y WT. Verificar con tests:
  - el texto de Ctx menciona el porcentaje de contexto usado;
  - el de WT con `?` dice que el último cálculo falló;
  - el de WT con `*` dice que la sesión está dentro de un worktree.
- [x] 3.4 Verificar que el texto no cambia: un test compara con `substring-no-properties` las filas de un registro de prueba contra el texto esperado antes del cambio. Además, la suite existente del panel y de los worktrees debe pasar sin modificar ningún test.
- [x] 3.5 Verificar en el buffer real que los faces sobreviven a la impresión: un test abre el panel, imprime con `tabulated-list-print`, incluida una celda truncada por ancho, y lee el face en el buffer.

## 4. Capturas y verificación integrada (D7)

- [x] 4.1 Hacer que `docs/screenshots/render.el` cargue `modus-vivendi` y regenerar `docs/screenshots/panel.png` y `dispatch.png` bajo Xvfb. Verificar a ojo que PERMISO se ve en rojo y negrita, TERMINÓ en verde, la fila MUERTA atenuada y Ctx alto en advertencia.
- [x] 4.2 Ejecutar `make clean`, `make compile`, `make lint` y `make test` sin warnings ni fallos inesperados, y `check-skips` con `.github/ci-allowed-skips`.
- [x] 4.3 Prueba manual: abrir el panel con sesiones reales y verificar que
  - los colores siguen al tema al cambiar entre `modus-operandi` y `modus-vivendi`;
  - `customize-face` sobre el face de PERMISO se ve en el siguiente refresco;
  - el panel se lee en `emacs -nw`.

## Workflow follow-up

- Abrir el PR hacia `dev` con las capturas nuevas y, tras el merge, el PR de `dev` a `main`.
- Archivar el change cuando el review y la prueba manual estén hechos.
