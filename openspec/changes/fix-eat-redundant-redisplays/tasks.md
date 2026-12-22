# Tasks

## 1. Redisplays sobrantes

- [x] 1.1 En `claude-manager-host-start` (`claude-manager-host-eat.el`), fijar en el buffer de la sesión las opciones de las decisiones 1 y 2 del diseño. Verificar con tests: (a) al volver de la lectura, el buffer contiene la salida y no queda ningún timer de cola pendiente; (b) tras una salida, ningún timer de eat para ese buffer vence en los segundos siguientes; (c) lo mismo con el buffer sin mostrar; (d) una salida partida en trozos deja el mismo contenido que entera; (e) los valores globales de las tres opciones y los de una terminal eat ajena no cambian. Los tests existentes siguen en verde.

## 2. Verificación integrada

- [x] 2.1 Ejecutar `make test` completo, `make lint` y `make compile`. Verificar que no hay fallos nuevos.
- [x] 2.2 Medir la CPU de Emacs PGTK con el código del change, no con las opciones puestas a mano, en la reproducción de la propuesta, con sesión visible y oculta. Verificar que queda por debajo del 60 % del valor sin el change en ambos casos.
- [ ] 2.3 Prueba manual en el Emacs del usuario con sesiones relanzadas: verificar que la CPU baja con el spinner activo y que no hay parpadeo molesto en respuestas largas ni al retomar una conversación larga.
