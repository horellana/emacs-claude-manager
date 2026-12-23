# Design

## Context

Claude Code lee la velocidad de la variable de entorno `CLAUDE_CODE_SCROLL_SPEED`. Comprobado con Claude Code 2.1.355 en eat, contando las líneas que se mueve la pantalla:

| Entorno del proceso | `env` en `--settings` | Líneas por evento de rueda |
|---|---|---|
| sin la variable | sin la clave | 1 |
| sin la variable | 3 | 3 |
| 5 | 3 | 3 |
| 5 | sin la clave | 5 |

claude-manager ya pasa `--settings` a cada sesión, local o remota, y todas generan ese JSON en `claude-manager-hooks-settings-for-command`.

## Goals / Non-Goals

**Goals:**
- Un único punto de código para sesiones locales y remotas.

**Non-Goals:**
- Cambiar la velocidad de una sesión viva.
- Actuar sobre sesiones que no usan la pantalla completa: ahí la rueda mueve el buffer de Emacs.

## Decisions

1. **Clave `env` del JSON de `--settings`.** Sirve igual en local y por ssh, y cumple la restricción de no tocar `~/.claude/settings.json`. Alternativas descartadas:
   - Variable en `process-environment`: no llega al host remoto sin cambiar además el comando ssh.
   - Enviar varios eventos de rueda por muesca desde Emacs: el efecto es el mismo, pero obliga a interceptar la entrada de eat.

2. **Valor por defecto 3.** Es el triple de recorrido con un coste de repintado casi igual. Un valor mayor hace más fácil perder el hilo de lo que se lee.

3. **`nil` omite la clave `env`.** Como `--settings` manda sobre el entorno del proceso, omitirla es la única forma de respetar el valor que el usuario ya tenga.

4. **Un valor no válido se trata como `nil`.** Una preferencia de scroll no debe impedir lanzar una sesión. El tipo de la opción ya evita el error en `customize`. El número se pasa como cadena, que es como se probó.

## Risks / Trade-offs

- [El usuario ya fijó `CLAUDE_CODE_SCROLL_SPEED` y el valor por defecto lo pisa] → el README lo explica y dice que `nil` lo respeta.
- [Una versión de Claude Code ignora o limita la variable] → el scroll queda como lo decida Claude Code; la sesión funciona igual. No se ha comprobado si hay un máximo.
- [El caso `nil` no se ha probado en una sesión remota] → usa el mismo código que en local, donde sí se midió.

## Migration Plan

No hay datos que migrar. Las sesiones vivas siguen como están hasta que se retoman. Para revertir el comportamiento basta con poner la opción en `nil`; para revertir el change, con revertir el commit.
