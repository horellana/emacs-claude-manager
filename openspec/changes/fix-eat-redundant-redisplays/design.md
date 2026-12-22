# Design

## Context

En Emacs PGTK, `pgtk_frame_up_to_date` encola el repintado de todo el widget en cada redisplay (`src/pgtkterm.c`, Emacs 31.1). El coste depende de los píxeles de la ventana, no de lo que cambió.

Con eat 0.9.4, cada salida de una sesión produce tres redisplays:

1. Emacs lee el pty, llama a `eat--filter` y redibuja (`src/process.c`, `redisplay_preserve_echo_area (12)`). El filtro solo encola, así que no hay nada nuevo que mostrar.
2. Entre 8 y 33 ms después (`eat-minimum-latency`, `eat-maximum-latency`), un timer procesa la cola.
3. A los 0,1 s (`eat-shell-prompt-annotation-correction-delay`), otro timer corrige las anotaciones de prompt. eat lo programa aunque `eat-enable-shell-prompt-annotation` sea nil, como en nuestras sesiones.

## Goals / Non-Goals

**Goals:**
- Un redisplay por lectura, en sesiones visibles y ocultas.

**Non-Goals:**
- Reducir el coste de cada repintado, que es de Emacs PGTK.
- Acelerar el scroll: cada paso es un repintado completo y midió unos 30 ms con y sin este change.
- Limitar la frecuencia con la que Claude Code escribe.

## Decisions

1. **Latencias a cero en el buffer de la sesión.** Con `eat-minimum-latency` y `eat-maximum-latency` a 0, `eat--filter` procesa la salida en el acto y el redisplay de la lectura ya la muestra. Alternativas descartadas:
   - Subir las latencias para agrupar más: Emacs redibuja igual en cada lectura, así que solo quita parte de los redisplays y añade retraso.
   - Un filtro propio o un advice: depende de funciones internas de eat.

2. **`eat-shell-prompt-annotation-correction-delay` a 3600 s en el buffer de la sesión.** eat no ofrece forma de no programar ese timer. Cada salida nueva lo cancela y reprograma, y eat lo cancela al terminar el proceso. En una sesión quieta se dispara como mucho una vez, al cabo de una hora, y no hace nada.

3. **Solo opciones públicas, con `setq-local`**, junto a las que `claude-manager-host-start` ya fija antes de `eat-exec`. Los valores globales no cambian.

## Risks / Trade-offs

- [Un redibujado grande llega en varias lecturas y se ve a medias] → puede haber algo más de parpadeo, porque eat ya no agrupa. No se ha comprobado visualmente: lo cubre la prueba manual. Si molesta, se revierte solo la decisión 1 y se conserva la 2, que por sí sola bajó la CPU de 72 % a 51 % en la misma reproducción.
- [Si se mata el buffer, el timer de 3600 s puede quedar vivo hasta dispararse] → comprueba que el buffer siga vivo y no hace nada.

## Migration Plan

No hay datos ni opciones que migrar. Las sesiones vivas siguen como están hasta que se relanzan o se retoman. Para revertir, basta con revertir el commit.
