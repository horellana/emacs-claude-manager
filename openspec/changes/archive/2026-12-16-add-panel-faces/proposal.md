# Proposal

## Why

Todas las celdas del panel son texto plano. Para saber qué sesión te necesita hay que leer la columna Estado fila por fila, y los datos secundarios (Herr., Sub, Ctx, WT, Host) pesan visualmente lo mismo que lo urgente. Con varias sesiones abiertas, una PERMISO o un contexto casi lleno pasan desapercibidos.

## What Changes

- El panel usa colores que codifican **cuánta atención necesita cada sesión**, no el tipo de dato:
  - PERMISO destaca como error y TERMINÓ como éxito, ambos en negrita, y el nombre de esas filas va en negrita;
  - TRABAJANDO queda sin color, ESPERA atenuada y las filas MUERTAS atenuadas enteras;
  - MUERTA (conexión) muestra el estado como advertencia, porque hay que actuar.
- Los datos secundarios van atenuados y solo destacan al cruzar un umbral:
  - Ctx en advertencia desde el 70 % y en error desde el 90 %;
  - Tiempo en advertencia cuando una sesión PERMISO o TERMINÓ lleva 5 minutos o más sin atender;
  - `?` de WT y de Host en advertencia; `—`, `…` y `local` atenuados.
- Cada color es un face propio con nombre `claude-manager-…`, agrupado en `claude-manager-faces` y personalizable con `customize-group`, `customize-face` o `set-face-attribute`.
- Los faces heredan de faces estándar (`error`, `warning`, `success`, `shadow`, `bold`, `font-lock-*`), así que se adaptan al tema del usuario. Ninguno fija colores.
- Los umbrales de Ctx y de Tiempo son `defcustom`.
- Tooltips (`help-echo`) en Estado, Ctx y WT que explican la celda.
- Las capturas del README se regeneran con un tema nativo para que muestren los colores.
- Fuera de alcance:
  - el dispatch (transient), que ya usa los faces de transient;
  - el encabezado de la tabla, que dibuja `tabulated-list` con `header-line`;
  - la línea de modo, donde el paquete no muestra nada.

## Capabilities

### New Capabilities

Ninguna.

### Modified Capabilities

- `session-panel`: nuevo requisito "Colores del panel adaptados al tema", que fija qué face lleva cada celda según el estado y los umbrales, que los faces sean personalizables y que no fijen colores.

## Impact

- `claude-manager-panel.el`: `defgroup`, `defface` y `defcustom` nuevos; las celdas de `claude-manager-panel--entries` se construyen con `propertize`.
- `claude-manager-worktrees.el`: la celda WT necesita distinguir `?`, `…` y la marca `*` para aplicar el face. El texto de la celda no cambia.
- Tests ERT nuevos para los faces de cada celda. Los tests actuales comparan texto con `equal` o `string=`, que ignoran las propiedades, así que siguen valiendo.
- `docs/screenshots/render.el` y las capturas del README.
- README: sección sobre cómo personalizar los colores.
- Sin dependencias nuevas.
