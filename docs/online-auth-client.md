# Cliente headless de autenticación

El cliente de `DungeonCritters::Online::AuthClient` ejecuta login, renovación y
cierre en hilos separados. Los tokens viven solo en memoria; una operación no
bloquea el juego local ni escribe credenciales o tokens en disco.

El juego usa `DungeonCritters::Online::GameAuth` como fachada. En producción se
construye con `base_url` HTTPS y `ca_file`; las pruebas pueden inyectar un
transporte controlado. `login` y `logout` devuelven inmediatamente una
operación; el juego debe consumir el callback o consultar `wait` fuera del
bucle principal. La fachada mantiene los tokens en memoria y solo expone el
estado autenticado y las cabeceras necesarias para otros clientes online.
Puede restaurar y persistir la sesión mediante DPAPI de Windows bajo el usuario
actual, en `%LOCALAPPDATA%\Dungeon Critters\auth-session.dat`; nunca escribe
tokens en la partida, `Saves/` ni en texto plano. Si la protección falla, la
sesión no se restaura y se informa el error, sin fallback inseguro.
La contraseña permanece temporalmente en memoria mientras se serializa y se
envía la petición de login; después la escena limpia su copia y nunca la
registra, renderiza ni incluye en resultados o errores.

`GameAuth` también expone `refresh` y `retry_pending_revocations`. Sus
resultados de login y renovación solo indican `{ "authenticated": true }`; no
devuelven tokens. Sus errores públicos contienen únicamente un código y, cuando
aplica, el estado HTTP. `GameAuthRuntime` ofrece la entrada usada por el juego:
se configura con `DUNGEON_CRITTERS_API_URL` y `DUNGEON_CRITTERS_CA_FILE`, y
`Scene_Map#update` entrega callbacks pendientes sin esperar la red. La escena
de cuenta se puede abrir desde el botón **Cuenta** del título o desde el menú
de pausa; ofrece login, registro, recuperación, gestión de alias y cierre de
sesión. Una cuenta sin verificar puede iniciar una sesión restringida:
el servidor bloquea perfil y nube con `email_verification_required`; Cuenta
ofrece reenviar el enlace y comprobar la verificación. El enlace vence en
30 minutos y se consume en el navegador. El cambio de correo no forma parte
de este hito.
El juego local sigue disponible sin red. Los eventos o scripts del
juego pueden llamar `GameAuthRuntime.login` y `GameAuthRuntime.logout`.

La escena recibe texto mediante `Input.get_text` y consume las acciones con
`Input.clear`, como las escenas de entrada de PSDK 26.62. No requiere abrir ni
cerrar un teclado virtual: esos métodos no existen en su módulo `Input`.
Los bindings de navegación se limitan temporalmente mientras la escena está
abierta y se restauran al salir.
La ventana muestra las opciones Entrar, Crear cuenta y Recuperar. Se cambia de
opción con izquierda/derecha, de campo con arriba/abajo y se confirma con Enter.
Recuperar usa solo el correo: las flechas no cambian a un campo oculto y el
primer Enter envía la solicitud.
Escape vuelve a la escena que abrió Cuenta (título o pausa), incluso si PSDK
entrega simultáneamente Escape como evento de texto. La cancelación se procesa
antes del texto para que ese evento no borre la acción de volver.

Cada operación devuelve un resultado con estado explícito:

- `success?`: la operación remota terminó correctamente.
- `cancelled?`: la respuesta llegó después de que otra operación invalidara la
  generación local. Es una cancelación lógica: no interrumpe necesariamente el
  hilo ni la petición de red. El cliente no instala esos tokens y revoca de
  forma compensatoria la sesión que la API pudo crear.
- `failed?`: la petición falló o la API no confirmó el contrato esperado.

El logout invalida siempre el estado local y detiene la renovación automática.
Antes de esperar la respuesta elimina también la sesión DPAPI, incluso si falla la
red; un error de borrado se muestra explícitamente. Si la
revocación remota devuelve `{ "revoked": true }`, el resultado confirma
`remote_revoked: true`. Si falla la red, no se informa un cierre remoto
exitoso: el resultado es `failed?`, aunque el juego local puede continuar sin
los tokens.

La escritura protegida y el cierre se serializan en la fachada. Las
finalizaciones de una generación anterior se cancelan, de modo que un login
concurrente no pueda volver a escribir la sesión después del logout.

Ante un fallo de red no puede garantizarse que el servidor haya recibido la
revocación. El cliente conserva una referencia privada en memoria y ofrece
`retry_pending_revocations`; esa operación solo reintenta revocaciones y nunca
restaura la sesión. Usa backoff acotado y reporta solo contadores mediante
`pending_revocations_status`. Ese contador es una instantánea protegida del
estado en memoria en el momento de la consulta; puede cambiar inmediatamente
después si termina otra operación concurrente.

Si un logout ya enviado pierde su respuesta, repetir `logout` reintenta el
pendiente. En ese contexto concreto, un `401` se interpreta como sesión ya no
activa y el resultado puede ser exitoso e idempotente con
`already_revoked: 1`. Un `401` del primer logout no se encola ni se transforma:
continúa siendo un error de autenticación distinto. La API v1 no diferencia en
su cuerpo entre sesión revocada y token inválido; esta distinción depende de
que el token esté en la cola de resultado incierto.

Las sesiones creadas por respuestas tardías se revocan automáticamente cuando
la red responde; si esa compensación falla, el resultado es `cancelled?` y
queda un pendiente. Cerrar el proceso pierde la cola: los pendientes no se
persisten, registran ni incluyen en resultados o errores. Sin red, la
revocación remota no está garantizada y el servidor debe aplicar su expiración
normal de sesiones.

La renovación automática se ejecuta desde `GameAuth#update`, sin bloquear el
ciclo gráfico. Los errores transitorios (timeouts, HTTP 408, 429 y 5xx) usan
un backoff finito y acotado; agotado ese límite se detienen los reintentos.
Un `401` durante la renovación invalida la sesión local inmediatamente, detiene
los reintentos y marca que se debe iniciar sesión de nuevo. La interfaz muestra
ese estado. Si los errores transitorios agotan el backoff, la interfaz muestra
que los reintentos se detuvieron. Si falta `DUNGEON_CRITTERS_API_URL` o
`DUNGEON_CRITTERS_CA_FILE`, la entrada de autenticación muestra que la
autenticación online no está configurada y no abre el teclado.
La URL debe ser HTTPS, no estar vacía y tener un host válido. El archivo CA
debe existir, ser legible y no estar vacío. Una configuración inválida se
rechaza y deja el servicio en estado no configurado sin abortar el arranque
del juego.

El cargador efectivo del PSDK carga primero los scripts base, después los
scripts del proyecto en orden numérico de carpeta y archivo. Por eso
`00000 AuthClient.rb` se evalúa antes que `00001 AuthScene.rb`; este último
instala el hook de `Scene_Map` cuando la clase ya existe.

## Evidencia del Hito 1: 2 de diciembre de 2026

- Suite completa con `bundle exec ruby test/run.rb`, Ruby 3.4 x64,
  PostgreSQL 17.12 local desechable y ruta del cargador PSDK configurada:
  **219 pruebas, 1542 aserciones, 0 fallos, 0 errores y 3 omisiones**.
  Las tres omisiones son las pruebas TLS reales de PostgreSQL, cuyo entorno
  de certificados no se configuró; no corresponden al transporte HTTPS del juego.
- El lote de cinco migraciones también pasó con `psql` 17.12: un error SQL
  inducido tras los archivos dejó cero tablas; la ejecución correcta creó
  las diez tablas y repetir el lote fue correcto. Solo se usaron bases locales
  desechables, no la base alojada.
- La API Rack real y PostgreSQL cubren registro, sesión restringida, reenvío,
  verificación, perfil sin alias, aislamiento de cuentas verificadas, rotación,
  recuperación de uso único, revocación y límites persistentes tras reiniciar
  la aplicación. El cliente también restaura un archivo DPAPI temporal.
  El correo se captura con un mailer sintético: no se llama a Resend.
- Ruby PSDK 3.0.6 i386: sintaxis de los scripts y comprobación directa DPAPI
  de guardar/leer, versión inválida, contenido cifrado corrupto y eliminación:
  correctas. No se ejecutó la suite Minitest completa en ese intérprete.
- El usuario confirmó visualmente las opciones de Cuenta y el retorno con
  Escape desde título y pausa. Las nuevas opciones de reenvío/comprobación
  y el ciclo con correo real todavía requieren validación gráfica.

**El hito no se declara completo.** Faltan entrega de correo real con una
cuenta de prueba, comprobación DPAPI bajo otro usuario Windows y validación
del ingress para límites IP. Argon2 se serializa por proceso; no se ha
validado una topología con varios procesos o réplicas.
El usuario autorizó el 8 de diciembre preparar una actualización directa a
producción sin ensayo de restauración. El respaldo cifrado y legible existe,
pero aún no se han aplicado migraciones ni desplegado el backend. El estado
operativo se registra en [Render staging](render-staging.md).

### Archivos modificados en esta continuación

- Implementación: [servidor](../server/lib/dungeon_critters_server.rb),
  [AuthClient](<../scripts/00001 Online/00000 AuthClient.rb>) y
  [AuthScene](<../scripts/00001 Online/00001 AuthScene.rb>).
- Pruebas: [cuenta](../test/server_auth_test.rb),
  [perfil HTTP](../test/server/profile_rack_test.rb),
  [integración PostgreSQL](../test/server_postgres_rack_integration_test.rb),
  [escena](../test/online/auth_scene_test.rb),
  [runtime](../test/online/game_auth_runtime_test.rb) y
  [DPAPI](../test/online/protected_token_store_test.rb).
- Documentación: este documento,
  [staging](render-staging.md), [recuperación](password-recovery-24.md) y
  [perfil](profile-alias-25.md).

No se crearon ni eliminaron archivos del proyecto en esa continuación.
Se conservaron los cambios anteriores y ajenos en ambos árboles. La evidencia
anterior se obtuvo sin commit, push, despliegue ni modificación de issues.
El 3 de diciembre el usuario autorizó publicar los cambios revisados del
hito y actualizar staging. El 8 de diciembre autorizó preparar el despliegue
directo en producción sin ensayo de restauración. El estado operativo y las
puertas todavía pendientes se registran en [Render staging](render-staging.md).
