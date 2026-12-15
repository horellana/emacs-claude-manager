# Design

## Context

- En local los checks corren con `guix shell --pure -m manifest.scm -- make …`. Las dependencias Lisp (eat, transient) llegan por `EMACSLOADPATH`, no por `package.el`. `make` arranca Emacs con `-Q`, así que `package-initialize` no corre.
- El manifest no fija canales (no hay `channels.scm`). Hoy resuelve Emacs 31.1, transient 0.13.8 y eat 0.9.4.
- Los tests usan binarios reales encontrados con `executable-find`: jq, emacsclient, base64, timeout, nc (`-U`, variante OpenBSD), ssh, script y perl. Tres tests se saltan si el usuario es root.
- `claude` nunca se ejecuta de verdad: el harness pone un stub en `PATH`.
- ERT en batch imprime un resumen con una línea `  SKIPPED  <nombre>` por cada test saltado. Lo comprobé con el test de ssh real.
- El repo es público y `dev` y `main` no tienen protección de rama.

## Goals / Non-Goals

**Goals:**
- Un check obligatorio por versión de Emacs que reproduzca `make compile && make lint && make test`.
- Que un skip inesperado o una ejecución como root cuenten como fallo, no como verde.

**Non-Goals:**
- Reproducir bit a bit el entorno Guix local.
- Correr los tests `:ssh` (piden un host real) o `:bench`.
- Instalar claude-code.el para T28.
- Probar Emacs snapshot.
- Publicar paquetes o desplegar nada.

## Decisions

### D1. Entorno: `setup-emacs` + apt, no Guix ni contenedor

Se usa `purcell/setup-emacs` para instalar Emacs, apt para las herramientas y `package.el` contra GNU ELPA y NonGNU ELPA para las dependencias Lisp.

- **Guix en el runner:** es lento en frío y difícil de cachear, porque el store vive en `/gnu/store` y depende de la base de datos del daemon. Tampoco da 30.1 sin fijar un commit viejo de Guix.
- **Contenedor:** corre como root por defecto, lo que saltaría tres tests más, y obliga a mantener una imagen.
- **Coste aceptado:** las dependencias de CI derivan respecto al manifest local.

### D2. Matriz: Emacs 30.1 y 31.1

- **30.1** prueba la versión mínima que promete `Package-Requires`.
- **31.1** es la versión que se usa en local.
- `fail-fast: false`, para que un fallo en una versión no oculte el resultado de la otra.

### D3. Dependencias Lisp

- **eat:** se instala desde NonGNU ELPA en un directorio del workspace.
- **transient en el job 30.1:** se usa el que trae Emacs, para acercarse al mínimo que se promete. La primera tarea verifica qué versión es. Si es menor que 0.7, el job instala desde GNU ELPA la versión más reciente y se documenta.
- **transient en el job 31.1:** el más reciente de GNU ELPA.

Los directorios de los paquetes instalados se exportan en `EMACSLOADPATH`, terminado en `:` para conservar el load-path estándar. Así el `Makefile` y `-Q` quedan como están.

Alternativa descartada: añadir `package-initialize` al `Makefile`. Cambiaría también el entorno local.

### D4. Herramientas del sistema (apt)

`jq`, `netcat-openbsd`, `openssh-client`, `bsdutils` (`script`) y `perl`. coreutils, procps y make ya vienen en `ubuntu-latest`.

Un paso previo comprueba con `command -v` que todas existen, para que una ausencia falle con un mensaje claro y no como un test raro.

Hay que verificar que `emacsclient` de setup-emacs está en `PATH`.

### D5. Un job por versión, pasos en orden

El orden es:

1. `id -u` distinto de 0.
2. `make compile`.
3. `make lint`.
4. `make test`, con la salida guardada en un archivo con `tee`.
5. Verificación de skips.

No hay jobs separados para compile, lint y test, porque repetirían la instalación. Tampoco hay un `test-unit` previo, porque `test` ya lo incluye.

### D6. Allowlist de skips

Un script en `.github/` (shell o awk) extrae los nombres de las líneas `SKIPPED` del resumen de ERT. Falla si alguno no está en la lista:

- `claude-manager-real-host-preflight-and-remote-events-reach-the-local-server`
- `claude-manager-host-eat-nw-height-changes-are-followed-with-the-old-package-loaded-and-in-use`

Se usa una lista de nombres y no un conteo, porque un conteo deja pasar un test que empieza a saltarse mientras otro deja de hacerlo.

### D7. Triggers

- `pull_request` con `branches: [dev, main]`. Prueba el commit de merge del PR.
- `workflow_dispatch`, para lanzarlo a mano.
- `concurrency: ci-${{ github.ref }}` con `cancel-in-progress: true`.
- Sin `push`: la protección de rama exige "branches up to date", lo que cubre el caso de una base desactualizada.
- Nunca `pull_request_target`: los PR desde forks corren con un token de solo lectura y sin secretos.

### D8. Seguridad

- `permissions: contents: read` a nivel de workflow.
- Todas las actions fijadas por SHA de commit, con la versión en un comentario.
- `actions/checkout` con `persist-credentials: false`.
- `timeout-minutes: 20` por job.
- Ningún secreto.

### D9. Protección de ramas

El check obligatorio es `test (30.1)` y `test (31.1)` en `dev` y `main`, con `strict: true` (rama al día).

`tasks.md` deja el comando `gh api` exacto. Solo se ejecuta con aprobación explícita del usuario, después de que el workflow haya corrido verde al menos una vez, porque GitHub solo ofrece como obligatorios los checks que ya conoce.

El nombre del job y de la matriz son contrato: si se renombran, la protección queda esperando un check que ya no existe.

## Risks / Trade-offs

- [El código nunca se probó en 30.1 y el primer run puede fallar.] → Es el objetivo. Si el arreglo es pequeño, se hace en este cambio; si no, se abre un cambio aparte y se decide si se sube `Package-Requires`.
- [Las dependencias de CI derivan respecto al Guix local.] → El job 31.1 sigue de cerca el entorno local. Si una deriva molesta, se puede fijar la versión de eat.
- [Tests sensibles a tiempo (procesos, sockets, nc) pueden fallar de forma intermitente en runners compartidos.] → Un fallo intermitente se trata como bug del test. No se añaden reintentos automáticos.
- [Las actions fijadas por SHA no reciben parches solas.] → Actualización manual, o con Dependabot para `github-actions` si se quiere más adelante.
- [El formato de ERT para `SKIPPED` podría cambiar entre versiones.] → El script falla también si no encuentra la línea `Ran N tests`, para no pasar en silencio.

## Migration Plan

1. Mergear el workflow a `dev` por PR. Ese mismo PR ya ejecuta el CI.
2. Tras un run verde, y con aprobación del usuario, activar la protección en `dev` y `main`.
3. Rollback: borrar o desactivar el workflow y quitar la protección con `gh api -X DELETE …/protection`.

## Resolved Questions

- Emacs 30.1 trae transient 0.7.2.2 (`lisp/transient.el` del tag `emacs-30.1`: `;; Version: 0.7.2.2`). Cumple el mínimo 0.7, así que el job 30.1 usa el transient incluido. El workflow imprime `emacs-version`, `transient-version` y la versión de eat en un paso de diagnóstico, para que cada run deje constancia.
- `purcell/nix-emacs-ci` ofrece `emacs-30-1` y `emacs-31-1`, ambas utilizables desde `setup-emacs`.
