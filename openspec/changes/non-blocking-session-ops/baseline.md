# Línea base: cuánto bloquean hoy los comandos de sesión

Medido el 2026-12-16 sobre `dev` (a157d9f), antes de cualquier cambio de este change.

## Método

- **Qué se mide:** el tiempo que tarda en volver la llamada a `claude-manager-create` o `claude-manager-resume`. Es el tiempo en que Emacs no lee el teclado. Un timer real no sirve para medirlo, porque Emacs ejecuta timers dentro de `accept-process-output` y `sleep-for` (comprobado en Emacs 31.1).
- **Carga:**
  - El stub de ssh (`test/bin/ssh-stub`) y el stub local de `claude agents`/`claude stop` van envueltos en un script que duerme `CM_BENCH_DELAY` segundos (0, 2 o 5) antes de cada llamada.
  - El lanzamiento de Claude Code se sustituye por una operación vacía, porque ya es asíncrono.
  - Las preguntas se responden que sí al instante; la contraseña del llavero es la correcta.
- **Repeticiones:** 5 por caso y retraso. Se da la mediana y el peor caso, en segundos.
- **Entorno:** Linux 7.3.6 x86_64, AMD Ryzen 7 PRO 4750U (16 hilos), GNU Emacs 31.1, `guix shell -m manifest.scm`.
- **Cómo repetirlo:**

  ```sh
  guix shell -m manifest.scm -- emacs -Q --batch -L . -L test -l ert \
    -l test/claude-manager-blocking-bench-test.el \
    --eval "(ert-run-tests-batch-and-exit '(tag :bench))"
  ```

## Resultados (antes)

| Operación | Retraso | Mediana (s) | Peor (s) |
|---|---|---|---|
| crear remoto | 0 | 0.24 | 0.28 |
| crear remoto | 2 | 2.26 | 2.29 |
| crear remoto | 5 | 5.22 | 5.27 |
| crear remoto, llavero bloqueado | 0 | 0.42 | 0.45 |
| crear remoto, llavero bloqueado | 2 | 4.49 | 4.54 |
| crear remoto, llavero bloqueado | 5 | 10.48 | 10.53 |
| retomar remoto, nada vivo | 0 | 0.24 | 0.25 |
| retomar remoto, nada vivo | 2 | 2.26 | 2.31 |
| retomar remoto, nada vivo | 5 | 5.23 | 5.26 |
| retomar remoto, segundo plano | 0 | 0.45 | 0.48 |
| retomar remoto, segundo plano | 2 | 4.50 | 4.53 |
| retomar remoto, segundo plano | 5 | 10.43 | 10.51 |
| retomar remoto, huérfano | 0 | 0.61 | 0.66 |
| retomar remoto, huérfano | 2 | 4.65 | 4.68 |
| retomar remoto, huérfano | 5 | 10.57 | 10.60 |
| retomar remoto, en la gracia | 0 | 13.35 | 13.51 |
| retomar remoto, en la gracia | 2 | 14.53 | 14.72 |
| retomar remoto, en la gracia | 5 | 23.07 | 23.10 |
| retomar local, nada vivo | 0 | 0.02 | 0.03 |
| retomar local, nada vivo | 2 | 2.03 | 2.03 |
| retomar local, nada vivo | 5 | 5.03 | 5.03 |
| retomar local, segundo plano | 0 | 0.06 | 0.08 |
| retomar local, segundo plano | 2 | 6.09 | 6.10 |
| retomar local, segundo plano | 5 | 5.02 | 5.03 |
| leer transcript local 2 MiB | 0 | 0.00 | 0.02 |

## Lectura

- **Cada llamada al host bloquea Emacs su tiempo entero.** Con 5 s de latencia, crear o retomar bloquea 5 s, y 10 s cuando hay segundo plano, huérfano o llavero (dos llamadas).
- **Retomar en la gracia del kill es el peor caso:** 13-23 s, porque repite el preflight cada segundo durante los 12 s de gracia.
- **"Retomar local, segundo plano" con 5 s no detecta la sesión en segundo plano.** `claude agents` agota su tope de 5 s y la consulta cuenta como "no hay segundo plano". El caso con 2 s refleja el camino real: consulta, `claude stop` y otra consulta, unos 6 s.
- **El transcript local de 2 MiB tarda menos de 20 ms:** queda por debajo del umbral de 50 ms, así que no se toca (non-goal del design).
- **Los peores casos posibles son mayores que lo medido.** No se midió un host que no responde, que agota los topes (10 s el preflight, 15 s cada parada).

## Resultados (después)

Pendiente (tarea 5.3).
