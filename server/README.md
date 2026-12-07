# Dungeon Critters API

La API es la única frontera entre el cliente y PostgreSQL/Supabase. El juego no
debe usar credenciales de Supabase ni conectarse directamente a la base de datos.

`GET /health` es público y devuelve solo `{"status":"ok"}` para la comprobación
de vida de Render; no comprueba la conexión a PostgreSQL ni la entrega de correo.

El despliegue requiere `DATABASE_URL`, `RESEND_API_KEY`, `RESEND_FROM_EMAIL` y,
opcionalmente, `PUBLIC_API_URL`. `RESEND_FROM_EMAIL` debe pertenecer a un dominio
verificado. Los secretos se configuran fuera del repositorio y no se escriben
en logs.

`render.yaml` prepara el servicio Free de staging con Ruby 3.4.4, Puma y
despliegues automáticos desactivados. Requiere el grupo de entorno existente
`dungeon-critters-staging-ca` con el certificado público de Supabase como
archivo `supabase-ca.cer`. El cliente PostgreSQL exige `verify-full` y utiliza
el certificado en `/etc/secrets/supabase-ca.cer`. En Render se configuran el
host del pooler de sesión, el usuario limitado y su contraseña mediante
`PGHOST`, `PGUSER` y `PGPASSWORD`; la URI sin credenciales deja que libpq lea
esas variables. No aplicar las migraciones a `public` existente.
El manifiesto no ejecuta migraciones ni garantiza que los recorridos de cuenta
estén listos. Para correo de prueba restringido al titular de Resend, se puede
usar `onboarding@resend.dev`; otros destinatarios requieren un dominio propio
verificado.

`ruby tools\prepare_isolated_staging_sql.rb` genera SQL transaccional para
crear `dungeon_critters_staging` a partir de las dos migraciones vigentes;
falla si el esquema ya existe, no modifica `public` y revoca acceso de PUBLIC,
anon, authenticated y service_role al esquema y sus tablas. Antes de ejecutar
el SQL, verificar que el proyecto de Supabase es el destino autorizado. Todavía
hay que preparar un rol de aplicación limitado y conexión TLS; no usar la
cuenta administradora de Supabase en Render.

`ruby tools\prepare_isolated_role_sql.rb` genera SQL para crear el rol
`dungeon_critters_staging_app` sin contraseña, darle permisos CRUD en el esquema
y habilitar RLS en sus tablas. La política concede al backend acceso a todas
las filas; el aislamiento entre cuentas se aplica en la API, no en esa política.
Configurar la contraseña por un canal seguro separado y comprobar el rol y la
conexión TLS antes de usar Render. El SQL rechaza un rol ya existente y no
altera los permisos de las tablas anteriores.

Los tests sustituyen Resend por un doble; no se ha enviado correo real. La
configuración externa de PostgreSQL, Resend y el dominio debe verificarse antes
del despliegue. El enlace de verificación contiene el token en el fragmento de
la URL y abre una página que pide confirmación antes de enviarlo por POST.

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
En la pantalla de cuenta, `Y` cambia entre inicio de sesión y registro. Tras
registrarse, hay que verificar el correo antes de iniciar sesión; el envío real
y el flujo gráfico aún deben comprobarse.

Argon2id usa formato PHC con `m=19456`, `t=2`, `p=1`. Los tokens se almacenan
solamente como SHA-256, la renovación rota el token y cada cuenta mantiene como
máximo cinco sesiones activas.

El adaptador de cuentas PostgreSQL recarga el estado dentro de cada transacción
y usa un advisory lock para serializar operaciones de cuenta, incluidos los
hashes de contraseña. Así, varias instancias observan revocaciones y no pueden
renovar dos veces el mismo token. Las conexiones se cierran al terminar cada
operación. Este adaptador recarga/persiste las colecciones completas: su coste
debe medirse antes de aumentar el volumen; no es una validación de carga.

## Pruebas PostgreSQL locales

La suite normal no conecta a PostgreSQL. Para activar las pruebas de la API
opaca, usar una base local dedicada llamada `dungeon_critters_test`:

```powershell
$env:TEST_DATABASE_URL = 'postgresql://postgres@127.0.0.1:5433/dungeon_critters_test'
bundle exec ruby test\server_opaque_saves_postgres_test.rb
```

La contraseña se configura fuera del repositorio mediante el mecanismo local
de libpq, por ejemplo `pgpass.conf`; no incluirla en el comando ni compartir el
archivo. Cada prueba crea un esquema con nombre aleatorio, ejecuta ambas
migraciones y elimina solo ese esquema al terminar. No altera las tablas
existentes de `public`. El usuario de prueba necesita permiso para crear
esquemas. La URL rechaza destinos remotos, otras bases y parámetros de consulta.

Con `TEST_DATABASE_URL` configurada, `bundle exec ruby test/run.rb` incluye
también estas pruebas. Para volver a la suite sin PostgreSQL:

```powershell
Remove-Item Env:TEST_DATABASE_URL
```
