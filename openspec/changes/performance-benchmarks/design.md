# Design

## Context

El banco existe como scripts sueltos, usados el 2026-12-23 para `batch-idle-terminal-output`. Lo aprendido ahí condiciona el diseño:

- El ruido entre rondas iguales llegó a unos 9 puntos de CPU. Alternar las variantes en la misma máquina dio diferencias claras.
- Una ronda puede ser inválida sin que se note: una variante dejó el proceso falso a 10 lecturas por segundo en lugar de 20, y sus números parecían buenos.
- El coste crece con el historial, también en sesiones ocultas (3,2 % sin historial, 25,3 % con 5000 líneas, sin agrupar).

De GitHub (documentación consultada el 2026-12-23): el runner estándar de un repo público tiene 4 CPU y 16 GB. La caché es de 10 GB por repo y borra lo que nadie usa en 7 días. Una caché creada en un pull request solo la puede leer ese mismo pull request; una creada en `main` la leen todos.

`make test-bench` tiene cuatro benchmarks de tiempo de espera y de entrega de eventos. Uno solo tarda más de 90 s, porque simula hosts lentos.

## Goals / Non-Goals

**Goals:**
- Detectar que un cambio encarece dibujar, procesar salida o escribir, y encontrar qué commit fue.
- La misma medición en CI y en la máquina de un desarrollador.

**Non-Goals:**
- Un número de CPU absoluto que valga entre máquinas.
- Medir Claude Code de verdad, ni sesiones remotas.
- Medir el panel, los hooks o los procesos auxiliares. El banco solo carga la terminal de las sesiones (`claude-manager-host-eat`); de los eventos se mide su entrega.
- Bloquear o retrasar merges.
- Correr la suite de tests con el Emacs parcheado.

## Decisions

1. **Comparar dos árboles, no contra un umbral fijo.** Las máquinas de CI varían entre ejecuciones. El mismo job mide la base y la versión nueva alternando rondas (A B, B A, …), cada una en su propio Emacs. Se publica la mediana de la diferencia por ronda, con mínimo y máximo. El banco es siempre el del commit que se ejecuta y solo cambian las fuentes del paquete, así que sirve aunque la base no tenga el banco o una opción nueva.

2. **Escenarios.**

   | Escenario | Qué detecta |
   |---|---|
   | 1 terminal visible, animada 20 veces por segundo | Coste de dibujar |
   | 4 terminales, 1 visible | Caso habitual |
   | 1 oculta con 5000 líneas de historial | Coste que crece con el historial |
   | Todo quieto | Trabajo de fondo que no debería existir |
   | Eco de una tecla tras reposo y tecleando seguido | Lentitud al escribir |

   Se añaden los dos benchmarks de entrega de eventos de `make test-bench`. Los de espera al crear o retomar siguen siendo manuales, por su duración.

3. **Descartar rondas inválidas.** Cada ronda comprueba que el proceso falso escribió a su ritmo, que la terminal muestra el fotograma y que la ventana mide lo pedido. Si no, la ronda se repite, y si se repite demasiadas veces, el job falla por banco roto. Un banco roto y una regresión se informan de forma distinta.

   Una regresión muy grande también produce rondas inválidas: Emacs no da abasto y el programa falso se frena. Por eso, si se agota el tope y todas las rondas inválidas fallaron en la versión nueva, se mide la base una vez más. Si falla, la culpa es de la máquina y es un banco roto. Si sale bien, el resultado es otro: "la versión nueva no se puede medir, posible regresión", con su propio código de salida. El job falla y no busca el commit, porque los demás tampoco se podrían medir. Los ecos se esperan varios segundos, para que uno lento cuente como lento y no como perdido.

4. **Emacs PGTK con el parche, compilado en CI y guardado en caché.** El repo guarda el parche (4,7 KB), y el workflow, la versión y el sha256 del código fuente de Emacs. Se compila sin compilación nativa (en `ubuntu-26.04`, el 2026-12-23: 1 min 50 s compilar y 1 s restaurar la caché, que ocupa 64 MB), con las dependencias de `apt`, como el resto del CI, que no usa Guix. La clave de la caché sale del parche, la versión, las opciones y la imagen del runner. Con una ejecución por semana, la caché puede haberse borrado; entonces se compila otra vez, unos 2 minutos. Alternativas descartadas:
   - El binario en git: 338 MB, más que el límite de 100 MB por archivo, y enlazado a `/gnu/store`, 2,2 GB con sus dependencias.
   - Un binario en una *release*: queda como plan B si compilar tarda demasiado. Obliga a publicar también sus fuentes (GPL).
   - Guix en CI: descargaría o compilaría más de 2 GB.

5. **Compositor sin pantalla: `weston` con el backend *headless* y GL por software** (`--renderer=gl`, `LIBGL_ALWAYS_SOFTWARE=1`), igual en CI y en local. La primera idea era `sway` con dibujo por software, suponiendo que el compositor no cambia la comparación. Medido el 2026-12-23, sí la cambia:
   - En local, una terminal visible gasta 84 % de un núcleo con `sway` y `pixman`, y 7,5 % con `sway` y GL. Probablemente `pixman` retiene el buffer de la ventana y GTK copia la ventana entera en cada fotograma; no se ha comprobado.
   - En CI, con `pixman`, el escenario de 4 terminales satura un núcleo con y sin agrupación, así que no distingue nada.
   - `sway` con GL no arranca en CI, porque exige un nodo DRM de render. `weston` no lo necesita.
   - `weston` y `sway` con GL dan lo mismo en local: 20 fotogramas presentados por segundo y 41 % de CPU sin agrupación (35 % con `weston` y GL por software).

6. **En local, con Guix.** `bench/manifest.scm` aporta `weston`, Python, la fuente y el Emacs parcheado, definido junto al parche. No se añade nada a `manifest.scm`, para no cargar el entorno de los tests. También se puede pasar otro Emacs con `EMACS=`.

7. **Una vez por semana, no en cada pull request** (decisión del autor, 2026-12-23). `bench.yml` corre los lunes sobre `main` y a mano, así que no añade espera al paso a producción. Tiene permiso solo de lectura y publica la tabla en el resumen.
   - **Base:** el commit de la última ejecución en `main` que terminó bien, leído del historial de GitHub Actions (permiso `actions: read`). No hay estado propio que guardar. Compararse con "hace 7 días" daría por buena una regresión sin arreglar a la semana siguiente.
   - **Sin cambios** en las fuentes del paquete desde la base, termina bien sin medir.
   - **Con una regresión, el job falla.** No bloquea nada y es lo que avisa. Como la base no avanza, seguirá fallando hasta que se arregle.
   - **Aceptar un empeoramiento, o fijar la primera base:** una ejecución manual en `main` que use como base ese mismo commit. Al terminar bien pasa a ser la base.
   - **La base tiene que ser un antepasado** del commit medido. Si no, la búsqueda no tendría un tramo de historia que recorrer.
   - **La entrega de eventos también hace fallar el job** si su p99 llega a 50 ms o si falta alguna de sus dos mediciones. En CI dio 0,05 a 0,11 ms.
   - `bench.py` sigue saliendo con 0 aunque haya empeoramientos, para uso local. Una opción lo hace fallar, con un código distinto del de banco roto.

8. **El margen se decide con datos.** Medido el 2026-12-23 en CI (tarea 1.3), con `main` contra sí mismo en 6 ejecuciones y contra `main` sin agrupación en 2, cada una de 6 rondas y en su propio runner:

   | Escenario | Igual: medianas | Igual: rondas sueltas | Sin agrupación: medianas | Margen |
   |---|---|---|---|---|
   | 1 visible | -0,09 a +0,16 | -0,33 a +0,59 | +8,9 y +12,9 | 1 punto |
   | 4, 1 visible | -0,23 a +0,13 | -0,91 a +0,78 | +9,0 y +12,6 | 1 punto |
   | 1 oculta, 5000 líneas | -0,02 a +0,26 | -0,69 a +0,72 | +6,5 y +7,7 | 1 punto |
   | Todo quieto | 0,00 | 0,00 | 0,00 | 0,5 puntos |
   | Eco tras reposo | -0,10 a +0,23 ms | -0,27 a +0,50 ms | +0,07 y -0,24 ms | 1 ms |
   | Eco seguido | -0,10 a +0,06 ms | -0,31 a +0,18 ms | -0,04 y +0,03 ms | 1 ms |

   Cada margen queda por encima de la peor ronda suelta entre versiones iguales. Una ejecución de 6 rondas tardó unos 9 min 20 s, con la preparación incluida.

   Los márgenes valen para CI. Un portátil con otras cosas en marcha es más ruidoso: en local, una ronda suelta llegó a 3,5 puntos de diferencia entre versiones iguales. Ahí conviene mirar también el mínimo y el máximo. En la comprobación final en local, `HEAD` contra sí mismo con 6 rondas no marcó nada (medianas de -0,4 a 0,0 puntos y de -0,1 a +0,3 ms), pero hubo rondas sueltas de 2,5 puntos y, en el eco tras reposo, de 5,9 ms.

9. **Buscar el commit con `git bisect run`.** Arranca sola si hay regresión, y en local con un objetivo del `Makefile` que recibe el commit bueno y el malo.
   - Solo prueba commits que tocan las fuentes del paquete: `:(glob)*.el`, porque `*.el` a secas incluye también los de `test/`.
   - Cada paso compara el commit con su antepasado común con la base buena. En una historia lineal es la propia base. En una rama creada antes que ella, evita que parezca mala solo por no tener una mejora posterior. Se mide solo el escenario que más empeoró en relación con su margen, y el commit es malo si pierde al menos la mitad de lo que perdió la versión nueva. Ese corte queda lejos de los dos extremos y resiste mejor el ruido que el margen.
   - Un commit que no compila o que no se puede medir se salta (código 125), pero antes se repite una medición que ya salió bien. Si esa también falla, el banco está roto y la búsqueda se aborta sin señalar a nadie.
   - Si git no puede decidir, porque solo quedan commits saltados o ninguno, da la lista de candidatos o un "no concluyente".
   - Al terminar, compara el commit encontrado con su padre. Si la diferencia se confirma, lo da como culpable; si no, como sospechoso. Si es un merge, tiene que confirmarse frente a todos sus padres: frente a uno solo, la diferencia incluye todo lo que trae la otra rama.
   - Trabaja en un clon temporal, para no mover el `HEAD` ni los cambios sin commit de quien lo lanza.
   - Si la búsqueda falla, el job informa igual de la regresión.

   Con 20 commits, que es lo que entró en `main` en la semana anterior al 2026-12-23, son unos 5 pasos. En CI, el 2026-12-23, con la agrupación quitada en un commit intermedio de 7, la búsqueda señaló ese commit en las dos ejecuciones, con unos 90 s por paso y 19 minutos de job en total. Alternativa descartada: medir todos los commits de la semana, que cuesta más y no da un resultado más claro.

## Risks / Trade-offs

- [El ruido de CI tapa regresiones pequeñas] → Se acepta. El objetivo son las grandes, como perder la agrupación (de 13 % a 42 %). El resto se mide en local.
- [El parche se escribió con un LLM y su autor lo marcó "solo para uso local"; este repo es público] → El autor autorizó publicarlo aquí el 2026-12-23 (tarea 1.1). Está en `bench/pgtk-damage.patch`, con su origen, la licencia de GNU Emacs (GPL 3 o posterior) y una nota: no enviar a GNU Emacs, que no acepta código generado por LLM.
- [El parche deja de aplicar en una versión nueva de Emacs] → La compilación falla a la vista. No hay vuelta silenciosa a un Emacs sin parche.
- [Una regresión llega a producción y se ve hasta una semana después] → Se acepta para no retrasar los merges. Antes de un paso delicado se puede lanzar a mano.
- [Varias regresiones a la vez] → La búsqueda encuentra una por ejecución. Al arreglarla, la siguiente ejecución señala la otra.
- [Muchas regresiones pequeñas quedan bajo el margen y pasan a la base] → Se acepta. Comparar a mano con una base antigua las muestra juntas.
- [El banco usa funciones internas de `claude-manager-host-eat`; si cambian, la base antigua no se puede medir] → Sale "banco roto". Se adapta el banco y se fija una base nueva a mano.
- [El ruido engaña a un paso de la búsqueda] → El corte a la mitad y la comprobación final con el padre. Un sospechoso no se presenta como culpable.
- [GitHub desactiva los cron de un repo público tras 60 días sin actividad] → Se reactiva a mano. Sin commits tampoco hay regresiones que buscar.

## Migration Plan

No afecta a los usuarios. Para volver atrás basta con borrar el workflow.
