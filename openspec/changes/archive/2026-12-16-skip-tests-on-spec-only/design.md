# Design

## Context

Ver proposal.md (Why). `dev` y `main` exigen el check `test (31.1)` con `strict: true`. El job `test` es una matriz con una sola entrada (`emacs: ['31.1']`).

## Goals / Non-Goals

**Goals:**
- Que un PR que solo toca `openspec/` no corra la suite, quede mergeable y se valide con el CLI de OpenSpec.

**Non-Goals:**
- Un filtro de rutas general (docs, README).

## Decisions

**D1. No usar `paths-ignore` en el trigger.** Si el workflow no corre, el check obligatorio `test (31.1)` nunca reporta y el PR queda bloqueado esperándolo.

**D2. Saltar los pasos, no el job.** Un job de matriz saltado con `if:` a nivel de job reporta su nombre sin expandir (`test (${{ matrix.emacs }})`), y eso no coincide con el check obligatorio. Por eso el job `test` siempre corre: hace el checkout y luego cada paso lleva `if: needs.changes.outputs.tests == 'true'`. Cuando no hay que testear, el job termina en verde en segundos.
- Alternativa descartada: quitar la matriz para poder saltar el job entero. Se descarta porque cambiaría el nombre del check.

**D3. La decisión vive en un script testeable.** `.github/scripts/ci-changes` lee rutas por stdin e imprime `tests=true|false` y `openspec=true|false`, en el formato de `$GITHUB_OUTPUT`. Ante una lista vacía o una ruta sin nombre responde `true` en ambos (fail-safe: probar de más antes que de menos). Se prueba con ERT igual que `check-skips`.

**D4. Los archivos del PR salen del commit de merge.** En `pull_request`, el checkout es `refs/pull/N/merge`, y su primer padre es la punta de la base. `git diff --name-only --no-renames HEAD^1 HEAD` con `fetch-depth: 2` da exactamente lo que el PR cambia al mergearse. `--no-renames` lista también la ruta de origen, así que mover un archivo de código a `openspec/` cuenta como tocar código. En `workflow_dispatch` no hay base, así que corre todo.

**D5. El job `openspec` es opcional por ahora.** Usa Node 22 (el CLI pide `>=22.20.0`) con `actions/setup-node` fijada por SHA, y `npm install -g @fission-ai/openspec@2.4.1` con la versión exacta, la misma que se usa en local. Volverlo obligatorio en la protección de ramas lo decide el usuario.

## Risks / Trade-offs

- [Un PR mezcla `openspec/` y código, y alguien supone que se saltaron los tests] → Cualquier ruta fuera de `openspec/` activa los tests (D3); lo cubren los tests del script.
- [El CLI publicado en npm cambia de comportamiento] → Versión exacta fijada, y se actualiza a mano junto con la de Guix.
