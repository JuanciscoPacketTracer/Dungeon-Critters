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

Rutas: `POST /v1/accounts`, `POST /v1/accounts/verify-email`,
`POST /v1/sessions`, `POST /v1/sessions/refresh`,
`DELETE /v1/sessions/current` y `GET /v1/sessions/current`.

Argon2id usa formato PHC con `m=19456`, `t=2`, `p=1`. Los tokens se almacenan
solamente como SHA-256, la renovación rota el token y cada cuenta mantiene como
máximo cinco sesiones activas.
