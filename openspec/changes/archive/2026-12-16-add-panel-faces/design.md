# Design

## Context

- `claude-manager-panel--entries` construye cada fila como un vector de strings planos. El panel se refresca cada segundo mientras está visible.
- `tabulated-list-print-col` trunca con `truncate-string-to-width`, que conserva las propiedades de texto, e inserta la etiqueta tal cual. Por eso un `propertize` en la celda llega intacto al buffer, sin tocar la impresión.
- La celda WT la arma `claude-manager-worktrees-format-cell`. El texto final mezcla el valor con las marcas `*` y `?`, o es `…`.
- Los tests actuales comparan celdas con `equal` o `string=`, que ignoran las propiedades de texto.
- Hoy no hay ningún `defface` en el paquete.

## Goals / Non-Goals

**Goals:**
- Que el color se adapte a cualquier tema, porque solo usa herencia de faces estándar.
- Que los faces y las reglas sean testeables sin depender del tema: los tests miran qué face lleva cada celda, no qué color tiene.

**Non-Goals:**
- Cambiar el texto, el ancho o el orden de las columnas.
- Colorear el encabezado, el dispatch o la línea de modo.

## Decisions

### D1. Faces con herencia, sin colores fijos

Cada `defface` tiene una sola spec `((t :inherit X))`, a veces con `:weight bold`. Ninguna fija `:foreground` ni `:background`.

| Face | Hereda de | Uso |
|---|---|---|
| `claude-manager-state-needs-permission` | `(error bold)` | estado PERMISO |
| `claude-manager-state-done` | `(success bold)` | estado TERMINÓ |
| `claude-manager-state-working` | `default` | estado TRABAJANDO |
| `claude-manager-state-idle` | `shadow` | estado ESPERA |
| `claude-manager-state-dead` | `shadow` | estado MUERTA |
| `claude-manager-state-lost-connection` | `warning` | estado MUERTA (conexión) |
| `claude-manager-name-attention` | `bold` | nombre en PERMISO y TERMINÓ |
| `claude-manager-dead-row` | `shadow` | todas las celdas de una MUERTA |
| `claude-manager-tags` | `font-lock-doc-face` | Tags |
| `claude-manager-elapsed` | `shadow` | Tiempo |
| `claude-manager-elapsed-overdue` | `warning` | Tiempo en espera prolongada |
| `claude-manager-tool` | `font-lock-function-name-face` | Herr. |
| `claude-manager-tool-permission` | `error` | Herr. en PERMISO |
| `claude-manager-context-high` | `warning` | Ctx ≥ umbral bajo |
| `claude-manager-context-critical` | `error` | Ctx ≥ umbral alto |
| `claude-manager-host-local` | `shadow` | `local` |
| `claude-manager-host-remote` | `font-lock-constant-face` | host remoto |
| `claude-manager-worktree-inside` | `bold` | la marca `*` de WT |
| `claude-manager-unknown` | `warning` | `?` de WT y de Host |
| `claude-manager-empty` | `shadow` | `—`, `…` y celdas vacías |

Sub y el valor de WT van sin face, igual que TRABAJANDO, para que lo destacado sea poco.

- **Por qué herencia:** así lo hacen `ibuffer`, `vc-dir` y `package`, y es lo que permite que los temas (modus, por ejemplo) definan el color.
- **Alternativa descartada:** specs por `(background dark/light)` con colores fijos, como `proced`. No sigue al tema y obliga a elegir colores a mano.
- **Nombres:** sin sufijo `-face`, como pide el manual de Elisp.
- **Grupo:** `(defgroup claude-manager-faces nil … :group 'claude-manager :group 'faces)`.
- **`:version`:** no se usa en los `defface`; el paquete no está en Emacs.

### D2. `face` en vez de `font-lock-face`

Las celdas se marcan con la propiedad `face`.

- **Por qué:** `font-lock-face` solo funciona si `font-lock-mode` está activo en el buffer, y `tabulated-list-mode` no lo garantiza.
- **Interacción con `hl-line-mode`:** su overlay solo pone el fondo, así que no tapa el color de primer plano.

### D3. Una función pura decide el face de cada celda

Una función recibe la sesión y la hora actual, y devuelve el face de cada columna. Prioridad:

1. Fila MUERTA: `claude-manager-dead-row` en todas las celdas, salvo el estado de una MUERTA (conexión). El estado de una MUERTA normal lleva la lista `(claude-manager-state-dead claude-manager-dead-row)`, para que personalizar `state-dead` siga teniendo efecto.
2. Valores especiales: `—`, `…` y vacío van en `empty`; `?` va en `unknown`.
3. Regla de la columna: umbral, estado o host.

`claude-manager-panel--entries` solo aplica `propertize` con el resultado.

- **Por qué:** se testea sin buffer ni tema, y cada regla es un caso de la tabla.
- **Costo:** un `propertize` por celda y fila en cada tick es despreciable frente al redibujo que ya hace `tabulated-list-print`.

### D4. WT por partes

La celda WT se arma concatenando partes con su face:

- el valor;
- `*` con `claude-manager-worktree-inside`;
- `?` con `claude-manager-unknown`.

`claude-manager-worktrees-format-cell` mantiene su firma y su texto, y devuelve el string con los faces de sus partes y su `help-echo` ya aplicados. Las ramas de `claude-manager-worktrees-cell` que no pasan por ella (`…` y `?` sin valor) también devuelven strings con face.

- **Por qué:** el `*` y el `?` son marcas distintas dentro de la misma celda. Colorear la celda entera mezclaría sus significados.

### D5. Umbrales como `defcustom`

- `claude-manager-panel-context-thresholds`: un cons `(BAJO . ALTO)`, por defecto `(70 . 90)`. El `:type` valida dos enteros.
- `claude-manager-panel-attention-delay`: segundos, por defecto 300.

Ambos se leen en cada refresco, así que un cambio con `setopt` se ve en el siguiente tick.

- **Alternativa descartada:** umbrales fijos. Los porcentajes razonables cambian con ventanas de contexto de 1M.

### D6. Tooltips con `help-echo`

`help-echo` es una string por celda, construida en el mismo paso que el face. Se aplica solo en Estado, Ctx y WT, que son las celdas cuyo valor no se explica solo.

- **Por qué:** `tabulated-list-print-col` ya respeta un `help-echo` presente en la etiqueta.

### D7. Capturas con un tema nativo

`docs/screenshots/render.el` carga `modus-vivendi` antes de dibujar el panel.

- **Por qué:** viene con Emacs, respeta los faces semánticos y es de alto contraste.
- **Alternativa descartada:** `emacs -Q` sin tema. Muestra pocos colores y el README no reflejaría el cambio.

## Risks / Trade-offs

- [Un tema no define `success` o `font-lock-doc-face` con color] → Aparece el face por defecto. La negrita y el texto siguen marcando la urgencia.
- [Demasiado color distrae] → Solo hay dos colores fuertes (error y éxito) y aparecen en las filas que piden atención. El resto va atenuado o sin color.
- [Tests que comparan con `equal-including-properties`] → Hoy no hay ninguno. Los nuevos tests de face usan `get-text-property`.
- [Un usuario fija un color en un face con `custom-set-faces`] → Es lo esperado. El escenario "faces sin colores fijos" verifica solo los defaults del paquete.

## Migration Plan

No hay migración: los faces son nuevos y el texto no cambia. Para volver atrás basta con revertir el commit.
