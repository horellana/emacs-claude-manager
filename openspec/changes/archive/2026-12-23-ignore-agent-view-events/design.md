# Design

## Context

El hook ya descarta las bifurcaciones: lee `$CLAUDE_JOB_DIR/state.json` y sale si tiene un `forkParentSessionId` que es un texto no vacío. Lo que no puede leer o no reconoce, lo envía.

Se midió el `state.json` en cada `UserPromptSubmit` y `Stop`, con una sonda en sesiones desechables, en local (Claude Code 2.1.355) y en `mac` (2.1.357), el 2026-12-23. Las dos máquinas dieron lo mismo, desde el primer evento:

| Origen del evento | `template` | `interactiveLineage` | `forkParentSessionId` |
|---|---|---|---|
| Sesión en primer plano | sin carpeta | sin carpeta | sin carpeta |
| La misma tras `←` y volver, y tras `/branch` | `bg` | `true` | no está |
| Agente lanzado desde la vista | `claude` | no está | no está |
| Agente lanzado con `@Explore` | `claude` | no está | no está |
| Bifurcación de `/fork` (solo en local) | `bg` | `true` | está |

No se midieron los agentes lanzados tras abrir la vista con `claude agents --agent TIPO`, ni estos dos campos en una copia de `/background`.

## Goals / Non-Goals

**Goals:**
- Que un agente lanzado desde la vista no cambie la fila.
- Que la fila nunca se congele mientras el usuario trabaja en su sesión.

**Non-Goals:**
- Mostrar esos agentes en el panel.
- Que la fila siga a un agente que el usuario abra dentro de su terminal: representa la sesión con la que se creó.
- Corregir filas cuya conversación ya cambió un agente.

## Decisions

1. **Exigir dos señales.** El hook descarta el evento si `template` es un texto no vacío distinto de `bg` y además `interactiveLineage` no es `true`. La regla de `forkParentSessionId` no cambia; basta con que se cumpla una de las dos. Los dos errores posibles no cuestan lo mismo: enviar de más cambia el id de una fila, como hoy; descartar de más la congela mientras se trabaja en ella. Con dos señales, si Claude Code cambia una sola, el evento se envía. Alternativas descartadas:
   - Solo `template`: si `bg` cambiara de nombre, todas las filas se congelarían tras `←`.
   - Solo la falta de `interactiveLineage`: si el campo desapareciera, pasaría lo mismo.
   - `template` igual a `claude`: no cubriría una plantilla con otro nombre.

2. **Una sola lectura.** Las dos reglas van en el mismo filtro de `jq`, con el tope de 2 s que ya existe, así que no hay procesos nuevos.

## Risks / Trade-offs

- [`template` e `interactiveLineage` son internos de Claude Code] → Si falta `template`, el evento se envía. La prueba manual comprueba los dos casos con la versión instalada.
- [Si cambiaran los dos campos a la vez, la fila se congelaría tras `←`] → Se acepta: es poco probable, y se nota porque la fila deja de cambiar. Se arregla retomando la sesión, que vuelve a primer plano.
- [Si el usuario abre el agente en la terminal de la fila, la fila no muestra su actividad] → Igual que con una bifurcación. Se documenta.
- [Si una copia de `/background` no tuviera estos valores, sus eventos se descartarían] → La fila ya está en MUERTA, y al retomar la copia se encuentra por `continued-in`. Se comprueba en la prueba manual.
