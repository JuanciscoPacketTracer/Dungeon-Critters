# Dungeon Critters API

La API es la única frontera entre el cliente y PostgreSQL/Supabase. El juego no
debe usar credenciales de Supabase ni conectarse directamente a la base de datos.

El despliegue requiere `DATABASE_URL`, `RESEND_API_KEY`, `RESEND_FROM_EMAIL` y,
opcionalmente, `PUBLIC_API_URL`. `RESEND_FROM_EMAIL` debe pertenecer a un dominio
verificado. Los secretos se configuran fuera del repositorio y no se escriben
en logs.

Los tests sustituyen Resend por un doble; no se ha enviado correo real. La
configuración externa de PostgreSQL, Resend y el dominio debe verificarse antes
del despliegue.

Rutas de cuenta: `POST /v1/accounts`, `POST /v1/accounts/verify-email`,
`POST /v1/sessions`, `POST /v1/sessions/refresh`,
`DELETE /v1/sessions/current` y `GET /v1/sessions/current`.

La API local también monta `GET/PATCH /v1/me/profile`,
`GET /v1/saves`, `GET /v1/saves/{slot}/versions`,
`GET /v1/saves/{slot}/versions/{version_id}`,
`POST /v1/saves/{slot}/versions` y `GET /v1/leaderboard`.
Las partidas se transportan como Base64 de los bytes nativos; el servidor
valida tamaño/hash y nunca deserializa `Marshal`. El score es declarado por el
cliente. `GET /v1/leaderboard` es público y devuelve `is_self` como booleano;
solo una sesión verificada marca la fila propia y la respuesta nunca expone
`user_id`. Ejecutar `002_opaque_saves_and_leaderboard.sql` en una base local
de prueba antes de cualquier entorno compartido; no aplicar migraciones remotas
sin aprobación.

El cliente del juego necesita `DUNGEON_CRITTERS_API_URL`,
`DUNGEON_CRITTERS_CA_FILE` y `DUNGEON_CRITTERS_COMPATIBILITY_ID`. El último
valor debe identificar de forma estable el build y los plugins compatibles;
sin él, la sincronización de partidas permanece desactivada. No incluir
certificados privados, tokens ni credenciales en el repositorio.

Argon2id usa formato PHC con `m=19456`, `t=2`, `p=1`. Los tokens se almacenan
solamente como SHA-256, la renovación rota el token y cada cuenta mantiene como
máximo cinco sesiones activas.
