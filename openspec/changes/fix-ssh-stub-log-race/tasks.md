# Tasks

## 1. Log del stub sin carreras

- [x] 1.1 Escribir un test de estrés que lance a la vez muchas invocaciones del stub, con argumentos de más de 8 KiB, mientras otra parte lee `claude-manager-remote-test-calls` en bucle. Debe comprobar:
  - ninguna lectura lanza error;
  - al final hay exactamente N llamadas, con el argv exacto de cada una.

  Se verifica mostrando que falla en local antes del arreglo, en 3 de 3 ejecuciones.
- [x] 1.2 Cambiar `test/bin/ssh-stub` y `claude-manager-remote-test-calls` a un registro por archivo con renombrado atómico (D1, D2). Se verifica con el test de 1.1 en verde y con los tests existentes del stub y de los helpers sin cambios de comportamiento.
- [x] 1.3 Adaptar los otros usos del log (D3): la creación del directorio en el helper, el reconocimiento de procesos del preflight y la búsqueda de la contraseña en `claude-manager-ssh-stub-test.el`. Se verifica con esos tests en verde y comprobando que la búsqueda de la contraseña recorre archivos reales, por ejemplo con un test que plante la contraseña en un registro y vea que la comprobación falla.
- [x] 1.4 Suite completa: `guix shell --pure -m manifest.scm -- make compile lint test`, con la salida pasada por `check-skips`. Se verifica con 0 fallos y solo los skips permitidos.

## 2. Integración

- [ ] 2.1 PR hacia `dev` con `test (31.1)` en verde; después, PR de `dev` a `main`.

## Workflow follow-up

- Archivar el cambio cuando esté en `main`.
