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
- Detectar que un cambio encarece dibujar, procesar salida o escribir.
- La misma medición en CI y en la máquina de un desarrollador.

**Non-Goals:**
- Un número de CPU absoluto que valga entre máquinas.
- Medir Claude Code de verdad, ni sesiones remotas.
- Bloquear merges desde el primer día.
- Correr la suite de tests con el Emacs parcheado.

## Decisions

1. **Comparar dos árboles, no contra un umbral fijo.** Las máquinas de CI varían entre ejecuciones. El mismo job mide la base y el PR alternando rondas (A B, B A, …), cada una en su propio Emacs. Se publica la mediana de la diferencia por ronda, con mínimo y máximo. El banco es siempre el del PR y solo cambian las fuentes del paquete, así que sirve aunque la base no tenga el banco o una opción nueva.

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

4. **Emacs PGTK con el parche, compilado en CI y guardado en caché.** El repo guarda el parche (4,7 KB), y el workflow, la versión y el sha256 del código fuente de Emacs. Se compila sin compilación nativa (en `ubuntu-26.04`, el 2026-12-23: 1 min 50 s compilar y 1 s restaurar la caché, que ocupa 64 MB), con las dependencias de `apt`, como el resto del CI, que no usa Guix. La clave de la caché sale del parche, la versión, las opciones y la imagen del runner. El workflow corre también al hacer push a `main`, solo para crear o renovar la caché, porque las de un pull request no se comparten. Si falta, el PR compila la suya. Alternativas descartadas:
   - El binario en git: 338 MB, más que el límite de 100 MB por archivo, y enlazado a `/gnu/store`, 2,2 GB con sus dependencias.
   - Un binario en una *release*: queda como plan B si compilar tarda demasiado. Obliga a publicar también sus fuentes (GPL).
   - Guix en CI: descargaría o compilaría más de 2 GB.

5. **Compositor sin pantalla: `weston` con el backend *headless* y GL por software** (`--renderer=gl`, `LIBGL_ALWAYS_SOFTWARE=1`), igual en CI y en local. La primera idea era `sway` con dibujo por software, suponiendo que el compositor no cambia la comparación. Medido el 2026-12-23, sí la cambia:
   - En local, una terminal visible gasta 84 % de un núcleo con `sway` y `pixman`, y 7,5 % con `sway` y GL. Probablemente `pixman` retiene el buffer de la ventana y GTK copia la ventana entera en cada fotograma; no se ha comprobado.
   - En CI, con `pixman`, el escenario de 4 terminales satura un núcleo con y sin agrupación, así que no distingue nada.
   - `sway` con GL no arranca en CI, porque exige un nodo DRM de render. `weston` no lo necesita.
   - `weston` y `sway` con GL dan lo mismo en local: 20 fotogramas presentados por segundo y 41 % de CPU sin agrupación (35 % con `weston` y GL por software).

6. **En local, con Guix.** `bench/manifest.scm` aporta `weston`, Python, la fuente y el Emacs parcheado, definido junto al parche. No se añade nada a `manifest.scm`, para no cargar el entorno de los tests. También se puede pasar otro Emacs con `EMACS=`.

7. **Workflow aparte e informativo.** `bench.yml` corre en los pull requests a `main` y a mano. Publica una tabla en el resumen del job, con permiso solo de lectura y sin comentar en el PR. Un empeoramiento se marca en la tabla, pero no falla el job. No es un check obligatorio.

8. **El margen se decide con datos.** La tarea 1.3 compara `main` consigo mismo varias veces para conocer el ruido. Con eso se fija el margen a partir del cual la tabla marca un empeoramiento. Hacerlo obligatorio será otro cambio.

## Risks / Trade-offs

- [El ruido de CI tapa regresiones pequeñas] → Se acepta. El objetivo son las grandes, como perder la agrupación (de 13 % a 42 %). El resto se mide en local.
- [El parche se escribió con un LLM y su autor lo marcó "solo para uso local"; este repo es público] → El autor autorizó publicarlo aquí el 2026-12-23 (tarea 1.1). Está en `bench/pgtk-damage.patch`, con su origen, la licencia de GNU Emacs (GPL 3 o posterior) y una nota: no enviar a GNU Emacs, que no acepta código generado por LLM.
- [El parche deja de aplicar en una versión nueva de Emacs] → La compilación falla a la vista. No hay vuelta silenciosa a un Emacs sin parche.
- [Un PR trae código que se ejecuta en CI] → El workflow usa `pull_request`, sin secretos y con permiso de lectura.
- [Nadie mira un resultado informativo] → El README pide revisarlo antes de aprobar un PR a `main`, y el cambio siguiente decide si se vuelve obligatorio.

## Migration Plan

No afecta a los usuarios. Para volver atrás basta con borrar el workflow.
