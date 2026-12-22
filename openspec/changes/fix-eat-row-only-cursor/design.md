# Design

## Context

`eat-exec` crea el proceso con el filtro `eat--filter`, que encola la salida y la pasa al parser de eat. El parser guarda los parámetros CSI en orden inverso, y para `H` y `f` llama a `(eat--t-goto (caadr params) (caar params))` (eat 0.9.4, `eat.el:3543`). Con un solo parámetro, la fila queda en `nil` y el número pasa como columna.

`claude-manager-host-start` ya engancha el proceso en `eat-exec-hook`, antes de que Emacs lea su primera salida.

## Goals / Non-Goals

**Goals:**
- Que lo que dibuja Claude Code quede en su fila, en sesiones locales y remotas, con el eat que el usuario tenga instalado.

**Non-Goals:**
- Corregir eat para el resto de Emacs. Conviene reportarlo a eat, pero este change no depende de ello.
- Otras secuencias que eat lea mal. `CSI n r` se lee con el mismo patrón, pero no aparece con un solo parámetro en la salida capturada de Claude Code.
- Averiguar por qué el `claude` del Mac usa la forma corta y el local no.

## Decisions

1. **Reescribir la salida antes de que la lea eat.** En el proceso de cada sesión, la salida pasa por una función que cambia `ESC[nH` por `ESC[n;1H` y `ESC[nf` por `ESC[n;1f`. Son equivalentes según el estándar, así que si eat corrige el bug la reescritura sigue siendo inocua. Alternativas descartadas:
   - Un advice sobre `eat--t-goto`: afecta a todas las terminales, y ahí `ESC[5H` ya no se distingue de `ESC[;5H`, que es correcta.
   - Redefinir el parser de eat: copia una función interna larga que cambia entre versiones.
   - Parchear el paquete en Guix: no arregla a quien instale eat por otra vía.

2. **Las secuencias partidas se retienen.** Emacs puede entregar `ESC[5` en una lectura y `0H` en la siguiente. Si un trozo termina en un prefijo posible de la secuencia (`ESC`, `ESC[` o `ESC[` con dígitos), ese final se guarda y se antepone al trozo siguiente. No retrasa nada visible, porque una secuencia incompleta no dibuja nada. Lo retenido es propio de cada sesión: dos sesiones no comparten estado.

3. **El resto de la salida pasa intacto.** Solo se tocan las secuencias con exactamente un parámetro numérico. `ESC[H`, `ESC[n;mH`, `ESC[;mH`, las privadas (`ESC[?...`) y las que terminan en otra letra no cambian.

4. **El trabajo por lectura es una búsqueda sobre el trozo recibido**, sin timers ni esperas: el filtro no bloquea Emacs.

## Risks / Trade-offs

- [El proceso termina con un prefijo retenido] → se pierde solo una secuencia incompleta, que no dibujaba nada.
- [Se compone con `eat--filter`, un detalle interno de eat] → se añade con `add-function` sobre el filtro del proceso, sin nombrar `eat--filter`, igual que ya se hace con el sentinel.

## Migration Plan

No hay datos ni opciones que migrar. Las sesiones vivas siguen como están hasta que se relanzan o se retoman. Para revertir, basta con revertir el commit.
