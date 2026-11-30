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
La contraseña permanece temporalmente en memoria mientras se serializa y se
envía la petición de login; después la escena limpia su copia y nunca la
registra, renderiza ni incluye en resultados o errores.

`GameAuth` también expone `refresh` y `retry_pending_revocations`. Sus
resultados de login y renovación solo indican `{ "authenticated": true }`; no
devuelven tokens. Sus errores públicos contienen únicamente un código y, cuando
aplica, el estado HTTP. `GameAuthRuntime` ofrece la entrada usada por el juego:
se configura con `DUNGEON_CRITTERS_API_URL` y `DUNGEON_CRITTERS_CA_FILE`, y
`Scene_Map#update` entrega callbacks pendientes sin esperar la red. Los eventos
o scripts del juego pueden llamar `GameAuthRuntime.login` y
`GameAuthRuntime.logout`.

Cada operación devuelve un resultado con estado explícito:

- `success?`: la operación remota terminó correctamente.
- `cancelled?`: la respuesta llegó después de que otra operación invalidara la
  generación local. Es una cancelación lógica: no interrumpe necesariamente el
  hilo ni la petición de red. El cliente no instala esos tokens y revoca de
  forma compensatoria la sesión que la API pudo crear.
- `failed?`: la petición falló o la API no confirmó el contrato esperado.

El logout invalida siempre el estado local antes de contactar la API. Si la
revocación remota devuelve `{ "revoked": true }`, el resultado confirma
`remote_revoked: true`. Si falla la red, no se informa un cierre remoto
exitoso: el resultado es `failed?`, aunque el juego local puede continuar sin
los tokens.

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
