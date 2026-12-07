# Roadmap activo: saves binarios y ranking declarado por el cliente

Estado: enfoque elegido por el usuario el 6 de diciembre de 2026. Este
documento es la guía activa de implementación. El enfoque previo de JSON
estructurado se conserva en
[`docs/archive/ROADMAP-NUBE-RANKING-ESTRUCTURADO-ANTERIOR.md`](docs/archive/ROADMAP-NUBE-RANKING-ESTRUCTURADO-ANTERIOR.md);
consúltalo solo si se reconsidera el enfoque.

La evidencia de staging/worktrees del archivo histórico no es evidencia del
estado actual. Antes de ejecutar un hito, consultar en GitHub los issues
vigentes, comentarios, relaciones y decisiones de #2, #8, #9, #16, #23–#45.
La especificación activa #9 y los tickets #34, #35, #37 y #41 ya describen
saves opacos y score declarado; #8 conserva la decisión anterior como
historial, #36 está supersedido/cerrado y #43 sigue abierto como gate humano
diferido. Verificar cuerpos y dependencias antes de cerrar cualquier issue.

## Resultado y alcance

El plan conserva los tres objetivos originales. La subida y el ranking pueden
completarse en esta entrega; la restauración remota sigue condicionada por el
gate humano de #43:

1. **Guardar:** crear una copia remota privada, por cuenta y ranura, del
   archivo nativo de guardado local confirmado.
2. **Cargar:** consultar historial y ramas; restaurar una versión remota solo
   después de validar el flujo en un segundo Windows mediante #43. Hasta
   entonces, descarga y restauración están fuera de aceptación.
3. **Ranking:** enviar con una versión el `client_score` declarado por el
   cliente y mostrar desde el juego la clasificación casual derivada de esos
   valores.

El juego sigue siendo local-first. Una caída de red nunca impide guardar o
continuar localmente. Cuenta y sesiones conservan las decisiones de
autenticación existentes. El servidor no interpreta el archivo de partida.

### Decisiones del nuevo enfoque

- **Save opaco:** subir y almacenar los bytes nativos exactos; el servidor
  nunca llama `Marshal.load`, construye objetos PSDK ni inspecciona el save.
- **Staging:** el usuario aprobó crear un esquema nuevo aislado en el proyecto
  de Supabase existente. El usuario confirmó después que ese proyecto es de
  producción y autorizó trabajar en él: preservar intactas las tablas y datos
  anteriores y usar exclusivamente un esquema aislado para las pruebas. Las
  cuentas y ranuras de prueba empiezan vacías. El usuario indicó que no desea
  preparar una copia previa porque las partidas actuales no son importantes;
  esto no satisface el requisito de ensayo de backup y restauración de #16.
- **Health:** el usuario aprobó `GET /health` público con respuesta mínima para
  Render. Es una comprobación de vida del proceso, no de PostgreSQL ni correo.
- **Restore diferido:** el usuario acepta el riesgo técnico de confiar en
  `Marshal` remoto para reconsiderarlo en el futuro, pero no hay un segundo
  Windows disponible. La restauración permanece desactivada y no es un
  criterio de aceptación de esta entrega.
- **Ranking declarado:** el cliente envía medallas, especies capturadas y
  tiempo de juego. El servidor comprueba tipos y límites básicos, pero no
  verifica que describan el progreso real. Los resultados pueden falsificarse;
  el ranking es casual, no antitrampas.
- **Versionado:** conservar `save versions` inmutables, `parent_version_id`,
  idempotencia, ramas de conflicto, historial y mejor resultado histórico.
  Las ramas de conflicto se retienen indefinidamente por decisión expresa;
  documentar el crecimiento de almacenamiento y no introducir borrado
  automático.
- **Aislamiento:** cada archivo es privado del propietario del `cloud slot`.
  No se ofrece compartir, importar archivos de otros usuarios ni descargar
  blobs en endpoints públicos.

La aceptación del riesgo se limita a deserializar el archivo elegido por el
usuario y a aceptar puntuaciones no verificadas. No autoriza debilitar TLS,
autenticación, aislamiento entre cuentas, manejo de secretos, integridad de
transporte, respaldo o protección contra pérdida accidental. Una copia de
respaldo puede recuperar los bytes del slot, pero no revierte efectos externos
si un `Marshal` malicioso ejecuta código.

## Estado actual de implementación

El worktree contiene API, cliente, cola, pantallas de cuenta/nube y ranking,
además de un hub en título, accesos directos desde pausa y una acción para
avanzar desde una rama local en conflicto. Esto no equivale a despliegue ni a
aceptación humana:

- **Acceso desde título:** se sustituyó el atajo X por la opción seleccionable
  `Cuenta y nube`, con navegación y confirmación del menú original. Las
  pruebas headless cubren teclado y ratón. La primera prueba gráfica detectó
  que la pantalla usaba `SpriteStack` fuera del espacio de nombres de PSDK;
  se corrigió a `UI::SpriteStack` también en historial y ranking; el usuario
  confirmó que puede abrirlos. La cuenta y el perfil
  usan `Input.get_text` de PSDK sin llamar a una API de teclado inexistente.
  La prueba gráfica de cuenta detectó además que Shift activaba controles del
  juego y que la ventana recortaba texto; se corrigieron los controles de
  escritura y las dimensiones, y F2 cambia entre registro e inicio de sesión.
  La siguiente prueba confirmó registro, correo e inicio de sesión, pero
  mostró superposición de mensajes y que Enter no guardaba el alias. Se
  corrigieron ambos problemas; el usuario confirmó que puede guardar el alias
  y verlo al volver a abrir el perfil.
- **API/migración:** `server/config.ru` monta la API opaca sobre la API de
  cuentas. Hay endpoints de perfil privado, slots, versiones, descarga y
  ranking, más una migración PostgreSQL. La retención de accepted versions
  (últimas diez y máximo 90 días, sin borrar la vigente) está codificada en la
  transacción; el orden de retención da prioridad explícita a la versión
  vigente para evitar exceder diez elementos cuando coinciden timestamps. Las
  pruebas cubren el repositorio en memoria y PostgreSQL 19.0 local en Windows.
  Ambas migraciones se ejecutaron en esquemas aislados; se verificaron bytes,
  idempotencia concurrente, subidas divergentes concurrentes, aislamiento de
  cuentas, paginación, retención, mejor histórico y rollback ante fallo tardío.
  Esto no valida carga sostenida ni el flujo completo en staging.
  Las conflict branches permanecen sin caducidad por decisión aprobada; medir
  y vigilar el crecimiento antes de producción.
- **Subida:** el guardado local confirmado captura los bytes, calcula SHA-256
  y conserva una cola JSON atómica en `%APPDATA%\Dungeon Critters`. La cola no
  guarda tokens, conserva ID/padre al reintentar, limita los reintentos
  automáticos y persiste el vínculo de cada ranura con su primera cuenta. Un
  cambio de cuenta detiene la subida en vez de reasignar la ranura.
  `DUNGEON_CRITTERS_COMPATIBILITY_ID` debe configurarse explícitamente; si
  falta, la nube permanece desactivada y el guardado local continúa. La escena
  de nube muestra estado por ranura y ofrece resolución explícita desde la
  rama local; la escena de cuenta ofrece reintento manual. Una rama local en
  conflicto crea una nueva subida con otro `upload_id` contra el padre vigente;
  el juego conserva la rama remota original. No se ha probado aún con sesiones
  reales ni fallos de red en PSDK.
- **Historial/restauración:** existe una pantalla autenticada de historial y
  selección. La descarga/restauración sigue desactivada y fuera de aceptación;
  #43 requiere una prueba humana en un segundo Windows. La resolución actual
  crea una nueva subida local contra el padre remoto vigente, conserva las
  ramas remotas y vuelve a pausar si el padre cambia de nuevo. Falta probar
  estos flujos en runtime gráfico.
- **Ranking:** API y pantalla paginada no bloqueante tienen pruebas enfocadas.
  Hay una escena autenticada para establecer el alias desde pausa y un hub de
  título que abre el ranking público; el menú de pausa conserva su acceso
  directo. La API y la UI usan `is_self` para destacar la fila propia sin
  exponer IDs; solo usuarios con alias participan. El usuario confirmó que la
  pantalla abre y se muestra vacía; la
  consulta pública de staging devolvió cero entradas.
- **Criterios canónicos:** #9 y los tickets operativos fueron alineados al
  contrato opaco/declarado; #36 se cerró como supersedido y se retiraron sus
  dependencias obsoletas de #37 y #41. #43 sigue abierto y no se declara
  satisfecho.
- **Arranque de cuentas:** se reprodujo y corrigió el `NameError` al construir
  la API con PostgreSQL: `PostgresStore` estaba dentro de `InMemoryStore`.
  También se corrigieron la consulta de columnas de sesión y el argumento de
  la ruta de sesión actual. Las operaciones recargan el estado bajo bloqueo
  transaccional; pruebas reales cubren registro/verificación con correo
  simulado, sesiones entre instancias, renovación concurrente, revocación y
  límite de cinco sesiones. El usuario recibió el correo real, verificó la
  cuenta e inició sesión; la pantalla había informado que no se confirmó el
  registro, por lo que la respuesta de esa solicitud sigue sin aclararse.
- **Servicios:** PostgreSQL 19.0 local está accesible en `127.0.0.1:5433`,
  con la base de prueba `dungeon_critters_test`. El usuario aplicó ambas
  migraciones y confirmó las ocho tablas; las pruebas automatizadas usan
  esquemas temporales y no modifican esas tablas de `public`. Supabase MCP
  respondió a consultas de estructura: `public` contiene tablas y datos del
  esquema anterior, incompatible con las migraciones locales. No aplicar
  `001`/`002` encima de ese esquema. El usuario aprobó aislar el esquema nuevo
  con cuentas de prueba nuevas dentro del proyecto de producción. Las herramientas
  disponibles no incluyen `apply_migration`. Se preparó
  `tools/prepare_isolated_staging_sql.rb` para generar la creación transaccional
  del esquema y sus tablas sin modificar `public`; el usuario la ejecutó en
  Supabase. La inspección remota confirmó ocho tablas vacías y ausencia de
  permisos para `anon`, `authenticated` y `service_role`. El usuario aplicó
  `tools/prepare_isolated_role_sql.rb`: se confirmó RLS y la política del
  backend en las ocho tablas, permisos CRUD del rol limitado sin TRUNCATE y
  ausencia de permisos CRUD de ese rol en las tablas de `public`. La política
  permite al backend acceder a todas las filas; la API separa las cuentas.
  El usuario configuró la contraseña fuera del chat y confirmó mediante `psql`
  que el rol se conecta y usa el esquema aislado. La prueba siguió la guía con
  `sslmode=verify-full` y certificado descargado. Se preparó
  `render.yaml` con Puma, Ruby 3.4.4, variables externas, TLS verificado y
  despliegue automático apagado; depende de un grupo de entorno con el
  certificado público de Supabase configurado por el usuario en Render.
  El usuario desplegó el commit `9fffcec`; `GET /health` devolvió
  `{"status":"ok"}` y `GET /v1/leaderboard` devolvió una lista vacía desde
  PostgreSQL. Ruby PSDK con un bundle público de CA verificó HTTPS hacia Render
  y recibió un 401 esperado al intentar iniciar sesión con credenciales falsas.
  Se corrigieron dos incompatibilidades del cliente: la respuesta real de
  `Net::HTTP` usa `code`, no `status`, y el servidor entrega el vencimiento
  como `expires_at`. Hay regresiones locales para ambos casos.
  El usuario confirmó correo, verificación e inicio de sesión en el juego;
  confirmó también que el alias persiste y que el ranking abre vacío. Falta
  verificar subida y ranking con resultados, una instalación de prueba y un
  segundo Windows.
- **Verificación local actual:** `bundle exec ruby test/run.rb`, con
  `TEST_DATABASE_URL` configurada, pasó con 149 pruebas y 1006 assertions, sin
  fallos, errores ni skips. Sin PostgreSQL, la suite anterior pasó con 113
  pruebas y 817 assertions. `ruby -c` del runtime PSDK pasó anteriormente para
  seis scripts y el servidor; la sintaxis del nuevo test y `git diff --check`
  también pasaron.
  La suite incluye las pruebas PostgreSQL y las nuevas regresiones de arranque
  y sesiones de cuentas. El comando opt-in y sus límites están en
  [`server/README.md`](server/README.md#pruebas-postgresql-locales).
  Esto no valida UI gráfica, guardados con datos reales, TLS ni restauración
  en otro Windows.

## Contrato de datos propuesto

La API actual aprobada usa JSON UTF-8. Para conservar un solo request JSON y
evitar multipart, el contrato adoptado usa Base64 del archivo nativo dentro de
un envelope JSON. Base64 añade aproximadamente un tercio al tráfico, pero las
partidas históricamente medidas son de 26–38 KB. PostgreSQL guarda los bytes
decodificados, no la cadena Base64. El límite inicial del código es 256 KiB y
debe reconciliarse con tamaños reales antes de desplegar.

Ejemplo orientativo para `POST /v1/saves/{slot}/versions`:

```json
{
  "upload_id": "opaque-id",
  "parent_version_id": "opaque-id-or-null",
  "game_version": "build-version",
  "psdk_version": "runtime-version",
  "compatibility_id": "build-and-plugin-fingerprint",
  "payload_base64": "base64-of-exact-local-save-bytes",
  "payload_sha256": "sha256-of-decoded-save-bytes",
  "client_score": {
    "medals": 0,
    "species_caught": 0,
    "play_time_seconds": 0
  }
}
```

Este shape implementa localmente el enfoque elegido, pero sigue siendo un
cambio contractual pendiente en GitHub. Requisitos:

- Mantener los recursos de #8: `GET /v1/saves`,
  `GET /v1/saves/{slot}/versions`, `GET /v1/saves/{slot}/versions/{version_id}`,
  `POST /v1/saves/{slot}/versions` y `GET /v1/leaderboard`. Las rutas de cuenta,
  sesión y perfil siguen su contrato aprobado.
- El servidor autentica la cuenta desde la sesión; ignora cualquier `account_id`
  que pudiera enviar el cliente. La ranura identifica el `cloud slot` dentro
  de esa cuenta.
- El servidor decodifica Base64 estrictamente, aplica límites tanto al cuerpo
  recibido como a los bytes decodificados y recalcula SHA-256 sobre los bytes
  exactos que almacenará. El hash detecta corrupción, no prueba que el contenido
  o el puntaje sean honestos.
- `upload_id` permanece idéntico al reintentar la misma operación; repetirlo
  con contenido distinto produce un error explícito. `parent_version_id`
  permite detectar escrituras concurrentes.
- `game_version`, `psdk_version` y `compatibility_id` sirven para impedir una
  restauración accidental en una instalación no compatible. Definir cómo se
  construye y compara `compatibility_id` con el build y plugins distribuidos.
  Son declaraciones del cliente, no prueba de autenticidad; no paran a un
  cliente malicioso.
- La respuesta de aceptación/conflicto, errores `application/problem+json`,
  paginación opaca e identificadores siguen las convenciones aprobadas de #8,
  salvo los cambios necesarios para payload y ranking. #9 es la fuente
  canónica vigente para el contrato.
- La descarga autenticada devuelve los bytes exactos y sus metadatos. El
  historial y el ranking públicos jamás devuelven el blob. La respuesta del
  ranking incluye `is_self` como booleano de visualización; solo una sesión
  verificada puede marcar su propia fila y nunca se devuelve `user_id`.

## Modelo de persistencia

Mantener el modelo pequeño y sin parsear objetos del juego:

- **`cloud_slot`:** propiedad de una cuenta, número de ranura local, versión
  vigente y metadatos de concurrencia. Una ranura local se asocia a un único
  cloud slot de la cuenta.
- **`save_version`:** ID opaco, padre, estado inmutable (`accepted` o
  `conflict`), bytes `BYTEA`, SHA-256, tamaño, versiones de juego/runtime,
  compatibility ID, score declarado, fecha de aceptación y `upload_id`.
  `cloud_slot.current_version_id` apunta a la versión vigente.
- **`leaderboard_entry`:** una fila pública por cuenta que apunta al mejor
  resultado histórico de las versiones aceptadas. El alias viene del perfil;
  la fecha de recepción la pone el servidor. No guardar correo, ranura ni
  bytes de la partida en la proyección pública.
- **Idempotencia:** guardar la huella de request ligada a cuenta, ruta y
  `upload_id`, de modo que retries reproduzcan el resultado original y una
  reutilización distinta se rechace.

Guardar una versión, actualizar la versión vigente o registrar una rama,
guardar idempotencia y comparar/actualizar el mejor resultado histórico debe
ser transaccional. Conflictos no cambian la versión vigente ni la entrada de
ranking. La resolución explícita crea una versión nueva; no fusiona blobs.
Aplicar la política actual de retener las últimas diez versiones aceptadas
durante 90 días por ranura; conservar las ramas de conflicto
indefinidamente según decisión explícita. El `parent_version_id` es una
referencia de procedencia, no una FK:
una versión padre puede expirar mientras su ID se conserva en una versión más
nueva. Las ramas de conflicto aún no caducan y pueden crecer sin límite. El
borrado de cuenta elimina también archivos y entradas de ranking
según el plazo aprobado; documentar cuándo expiran las copias de backup.

Al migrar una implementación JSON existente, inspeccionar primero tablas,
migraciones y datos. Añadir la representación binaria de forma reversible;
no interpretar, convertir ni eliminar versiones JSON existentes
automáticamente. Mantener cualquier ruta legacy solo si tiene consumidores
vigentes y retirarla después de comprobarlo.

Con el tamaño observado, diez saves binarios representan aproximadamente
260–380 KB por ranura antes de índices y copias. `BYTEA` en Supabase PostgreSQL
es suficiente para la v1; no introducir Supabase Storage ni otro object store
sin evidencia de que los límites, costes o retención lo requieran. Medir bytes
reales y crecimiento antes de producción.

## Flujos de información

### Subida

```text
Guardado local confirmado
  -> leer los bytes exactos del archivo local
  -> guardar pending snapshot (bytes + score + metadata + upload_id + parent)
  -> HTTPS verificado y sesión del usuario
  -> API: autorizar dueño del cloud slot, decodificar Base64, validar hash/tamaño
  -> transacción PostgreSQL: idempotencia + versión/conflicto + mejor score
  -> confirmación explícita de la API
  -> retirar solo ese pending snapshot y mostrar estado actualizado
```

El juego persiste localmente primero. Una operación incierta reintenta los
mismos bytes, score, `upload_id` y padre. Un nuevo guardado puede reemplazar
solo un pending snapshot aún no enviado de la misma ranura; nunca debe borrar
una operación en vuelo o en conflicto. La cola vive en almacenamiento privado
del usuario Windows, no contiene tokens y usa escritura atómica. DPAPI protege
tokens de sesión, no es necesario para los bytes de save.

### Historial y restauración futura

```text
UI autenticada -> listar versiones del cloud slot propio
  -> elegir versión -> API comprueba propiedad -> descargar envelope/bytes
  -> validar hash, tamaño y compatibility_id localmente
  -> escribir una copia aislada / nueva ranura recuperable
  -> confirmación humana -> cargador nativo del PSDK
  -> éxito: conservar copia y registrar resultado
     fallo: restaurar la partida previa y mostrar error accionable
```

Este flujo no forma parte de la aceptación actual: mantener la descarga y
restauración remota apagadas hasta el gate humano de #43. La restauración nunca
sustituye silenciosamente la partida actual. La
instalación destino debe coincidir con `compatibility_id`; no se migra ni
convierte automáticamente entre builds. Un hash válido no valida la
seguridad del contenido. La restauración de backup puede restaurar el archivo
del slot, pero no deshacer posibles efectos externos del código ejecutado.
El usuario acepta el riesgo técnico de `Marshal` remoto para una futura
reconsideración, pero no hay un segundo Windows disponible.

### Ranking

```text
POST de save version incluye client_score
  -> solo versión aceptada participa
  -> transacción actualiza best historical result por cuenta
GET /leaderboard (público; Authorization opcional)
  -> API pagina alias + posición + medallas + capturas + tiempo + fecha + is_self
```

El orden se mantiene como decisión vigente: medallas descendentes, especies
capturadas descendentes, tiempo ascendente; desempate por fecha de aceptación
y después ID de cuenta. Para la misma marca de una cuenta se conserva la
primera aceptada. Las ramas de conflicto y las cargas rechazadas no participan.
Las cifras se llaman declaradas/no verificadas en la documentación y la UI;
no prometer legitimidad. `is_self` es falso para visitantes sin una sesión
verificada y solo marca la propia fila para quien consulta autenticado; no
expone identificadores de cuenta.

## Servicios: qué permanece y qué cambia

| Servicio | ¿Se necesita? | Trabajo para este enfoque |
| --- | --- | --- |
| **Supabase PostgreSQL** | Sí, como base relacional de cuentas, sesiones, perfiles, cloud slots, versiones binarias, idempotencia y leaderboard. | Añadir migración para bytes `BYTEA`, metadatos/compatibilidad, scores declarados y restricciones/índices. El juego solo habla con la API Ruby; credenciales PostgreSQL nunca llegan al cliente. Verificar Data API privada, rol de aplicación, autorización por propietario, TLS, backups y restauración temporal antes de usar staging. No duplicar el blob en Supabase Storage. |
| **Resend** | Sí mientras sigan registro/verificación y recuperación por correo de #23/#24. No participa en upload/download/ranking. | Conservar el worker/outbox si el flujo existente lo necesita. Verificar dominio y remitente antes de enviar a testers arbitrarios. `RESEND_API_KEY` y `RESEND_FROM_EMAIL` son configuración del servidor; valores solo en secrets del proveedor, nunca en repo/logs/chat. |
| **Heroku** | No es requisito técnico. Es una opción de hosting; la decisión operativa #16 aprobó Render Free. | Usar un único staging/producción conforme a #16; por defecto, Render. La evidencia histórica de Heroku no demuestra que siga operativo ni autoriza costes, migraciones o envío de datos. Antes de migrar o apagar, verificar propietario, datos, releases, facturación y autorización. No mantener dos entornos activos por accidente. |
| **Render** | Sí para cumplir el destino aprobado por #16, salvo que el responsable apruebe otro proveedor. | Desplegar la API Ruby y el worker de correo requerido; comprobar persistencia externa (PostgreSQL), variables secretas, límites de request, health check, logs y proceso de recuperación. No depender del filesystem efímero para saves pendientes o base de datos. |
| **Object storage** | No para la v1. | Reconsiderar solo con mediciones de volumen, límites de PostgreSQL, costes o política de retención que justifiquen la complejidad adicional. |

### Claves, tokens y configuración

- `Authorization: Bearer` identifica una sesión; nunca se persiste dentro del
  save ni se registra. El cliente conserva tokens según la decisión existente
  (DPAPI bajo el usuario Windows).
- `upload_id`, `parent_version_id`, `payload_sha256` y `compatibility_id` son
  identificadores/metadatos, no secretos. No aceptar `account_id` del cliente
  como autoridad.
- `DATABASE_URL`, secretos de tokens/verificación y configuración de Resend
  son secretos del backend. Los nombres exactos se confirman en el código y
  proveedor elegidos; este roadmap no almacena valores.
- El save puede estar XOR-obfuscado por la configuración local. No tratar eso
  como cifrado; el servidor almacena los bytes tal como los produce el juego.
  No transmitir `saveKey` ni claves privadas en el envelope.
- No guardar tokens de sesión, correo ni datos secretos en el save pendiente,
  `client_score`, logs, entrada pública o respuesta del ranking.
- HTTPS valida CA y hostname. No usar `VERIFY_NONE`. Hash, Base64 y TLS cubren
  corrupción/transporte, no manipulación del score ni seguridad del `Marshal`.

## Cambios por componente

- **Cliente PSDK:** capturar los bytes del archivo guardado confirmado en vez
  de reconstruir JSON por adaptadores. La cola pending conserva bytes y envelope
  exactos. Reutilizar sesión, DPAPI, transporte HTTPS, estados por ranura y
  acciones de Cuenta/nube existentes; verificar en runtime Base64, límites de
  memoria y rutas efectivas.
- **API Ruby:** cambiar la subida para recibir envelope + `payload_base64`,
  decodificar estrictamente, recalcular hash y almacenar bytes opacos. Retirar
  la validación del documento estructurado y la derivación del ranking desde
  campos del save. Conservar autorización, idempotencia, `parent_version_id`,
  conflictos, errores tipados, historial y límites.
- **Catálogos y codecs:** dejar de exigirlos para estos recorridos. Eliminar
  configuraciones como catálogos de estado solo después de comprobar que ningún
  otro endpoint o herramienta las usa. No borrar codecs útiles a otros
  consumidores ni datos de versiones JSON históricas sin inspección.
- **PostgreSQL:** ampliar el esquema mediante migración compatible y probada
  para bytes, metadata y client score. No asumir el nombre o forma de las
  tablas actuales; comparar todas las migraciones y datos del entorno elegido.
- **UI:** mostrar claramente `pendiente`, `sincronizado`, `conflicto` o `error`;
  el ranking marca el score como declarado y resalta la fila propia solo con
  sesión. Mantener el restore desactivado y explicar el gate de #43; cualquier
  futura confirmación de restauración solo se habilita después de esa prueba.

## Hitos, dependencias y criterios de salida

Antes de cada hito, el agente debe leer el issue hierarchy vigente y las
instrucciones de [CLAUDE.md](CLAUDE.md), verificar la rama y el worktree, y
preservar cambios/partidas del usuario. No copiar worktrees completos ni
suponer que un prototipo o despliegue histórico está integrado.

### Hito 0 — Base, contrato y medidas

**Depende de:** inicio; no requiere servicios remotos.

- Confirmar base reproducible, orden de carga PSDK y flujo real de guardado.
- Determinar mediante lectura de solo bytes la ruta del archivo confirmado,
  si el archivo que produce el ciclo de guardado puede copiarse completo,
  formato/cabecera, tamaño real y builds de prueba; verificar disponibilidad
  de Base64 en Ruby PSDK. No imprimir contenidos ni tocar `Saves/` reales.
- Los contratos de #9, #34, #35, #37 y #41 ya fueron alineados al payload
  opaco y score declarado; #36 fue supersedido. Verificar de nuevo las
  dependencias nativas de esos issues antes de ejecutar fases posteriores.
- Confirmar versión de API, nombres de rutas y restricciones de Render,
  Supabase, correo y cuenta de prueba. El estado histórico de staging se
  vuelve a comprobar de forma autorizada.

**Salida verificable:** contrato de envelope y límites versionados en el repo;
decisiones en conflicto enumeradas; compilación de runtime y save sintético
reproducibles; ninguna partida o secreto expuesto.

### Hito 1 — Almacenamiento y API de save versions

**Depende de:** hito 0; autenticación/cuenta verificada existentes; base de
datos temporal.

- Crear migración para slots, blobs, versiones/conflictos, idempotencia y
  leaderboard, adaptada al esquema real sin re-aplicar migraciones a staging.
- Implementar subida JSON/Base64, hash de bytes decodificados, límites, dueño,
  padre vigente y respuesta accepted/conflict.
- Implementar listado paginado y descarga privada de bytes exactos.
- Mantener atomicidad entre save version, puntero vigente, deduplicación y
  mejor resultado; usar pruebas PostgreSQL aisladas.

**Salida verificable:** round-trip byte-a-byte con bytes sintéticos; pruebas de
hash incorrecto, Base64 inválido, tamaño, autorización cruzada, idempotencia,
reuso distinto de ID, padre obsoleto y rollback transaccional. El servidor no
instancia ni deserializa ningún objeto del save.

### Hito 2 — Captura, cola y subida desde el juego

**Depende de:** hito 1 y ciclo de guardado local confirmado.

- Capturar bytes solo después de confirmar el guardado local.
- Crear y guardar pending snapshot con vínculo de cuenta/ranura, score,
  compatibilidad, hash, padre e `upload_id` estable.
- Usar HTTPS en segundo plano, límites de retry, estado por ranura y acción de
  retry manual. El guardado local sigue disponible sin cuenta o red.
- No borrar una operación pending hasta observar aceptación del servidor.

**Salida verificable:** pruebas de juego/runtime para online, offline,
respuesta perdida, reinicio, repetición idempotente, dos cuentas/slots y
conflicto; indicador sincronizado solo después de aceptación confirmada.

### Hito 3 — Historial y resolución local de conflictos

**Depende de:** hitos 1–2, cuenta verificada, compatibilidad identificada y
criterios de #35/#37.

- Mostrar historial remoto y metadatos declarados sin presentar el score como
  verificado; mantener el acceso autenticado y aislado por cuenta.
- Permitir que el jugador elija la rama local para crear una nueva subida con
  el padre remoto vigente; no borrar las ramas de conflicto remotas.
- Mantener descarga/restauración apagada en esta entrega. #43 es un gate
  manual futuro y requiere un segundo Windows.

**Salida verificable:** conflictos se pausan por ranura, la rama local puede
avanzar desde el padre vigente sin sobrescribir ramas, y las pruebas confirman
que restaurar desde remoto sigue imposible con `remote_restore_enabled=false`.

### Hito 4 — Ranking desde el juego

**Depende de:** hito 1 (persistencia transaccional) y perfil/alias; puede
desarrollarse en paralelo con el hito 2 después de cerrar el contrato API.

- Asociar client score solo a una versión aceptada; persistir el mejor
  histórico de la cuenta, aunque versiones antiguas se poden.
- Implementar ranking público paginado sin sesión y presentación no bloqueante
  desde el juego, incluyendo posición, alias, medallas, especies capturadas,
  tiempo y fecha; manejar vacío, errores y resaltar la propia entrada solo
  cuando haya sesión.
- Presentar claramente que el score es declarado y no verificado.

**Salida verificable:** orden, desempate, empate repetido, mejor histórico,
exclusión de conflictos, paginación, privacidad, cliente que declara valores
distintos y pantalla probada en Windows.

### Hito 5 — Operación y aceptación de alcance actual

**Depende de:** hitos 1–4, #16 y criterios de prueba vigentes (#44–#45).

- Ejecutar CI Ruby 3.0, pruebas API/PostgreSQL aisladas, límites, concurrencia,
  aislamiento entre cuentas y pruebas del runtime PSDK distribuido de 32 bits.
- Ensayar backup y restauración PostgreSQL en base temporal; documentar
  retención de blobs y borrado de cuenta.
- Verificar Render, Resend, TLS, outbox, logs redactados, health check,
  límites/costes y rollback. Usar cuentas de prueba dedicadas.
- Dejar explícitamente #43 abierto hasta completar manualmente el recorrido
  de segundo dispositivo, sin IDs privados, emails, tokens ni contenido de
  save.

**Salida verificable:** los recorridos activos de subida y ranking pasan con
evidencia reproducible, servicio y respaldo recuperables y decisiones de
riesgo visibles. La restauración no se declara completa; requiere el gate
humano de #43. No confundir tests headless con aceptación gráfica o despliegue.

### Grafo resumido

```text
H0 contrato/base
  -> H1 API + BYTEA + versiones + scores
      -> H2 guardado local -> pending -> upload
          -> H3 historial + resolución local
      -> H4 leaderboard API/UI (tras cuenta/alias)
H1 + H2 + H3 + H4 -> H5 operación/aceptación (#16, #44, #45)
H3 -> restore futuro, solo tras prueba humana #43
```

La cuenta, verificación de correo, DPAPI, HTTPS y UI de título/pausa son
dependencias transversales. Releer los bloqueos nativos de GitHub: el grafo
anterior es orientativo y no sustituye las dependencias oficiales.

## Bloqueos y puertas humanas

1. **Contrato canónico:** #9, #34, #35, #37 y #41 están alineados al enfoque
   opaco/declarado; #36 está supersedido y cerrado. #43 sigue diferido y
   abierto. Confirmar el estado y las dependencias en GitHub antes de declarar
   cualquier criterio satisfecho.
2. **Save source y compatibilidad:** el inspector local informado por el
   usuario reportó `primary_saves: 6; inspected: 0; unavailable: 6`; las
   variables propias, user-data, nuzlocke y bayas quedaron indeterminadas.
   El flujo de bytes tras guardado confirmado debe probarse con una partida
   controlada, sin exponer ni modificar saves reales.
3. **Riesgo `Marshal`:** el usuario acepta ese riesgo para reconsiderarlo,
   pero restore permanece apagado hasta el gate humano de #43. Hash, TLS y
   autenticación no neutralizan ejecución de código; una copia recuperable
   tampoco revierte efectos externos.
4. **Ranking falsificable:** no hay forma de probar el score desde un blob
   opaco sin volver a parsearlo. El producto acepta manipulación; valida solo
   shape/rangos y no lo etiqueta como verificado.
5. **Staging/credenciales:** estado de Heroku/Supabase/Resend no comprobado en
   su totalidad. El usuario autorizó staging y Supabase permite consultar el
   esquema, pero sus tablas anteriores difieren de la base local:
   `cloud_slots` usa otro identificador, las sesiones separan vencimientos y
   los perfiles requieren `alias_normalized`. El usuario aprobó un esquema
   nuevo aislado, conservando el anterior intacto. El esquema y el rol limitado
   están creados y comprobados; el usuario desplegó staging y confirmó el
   acceso con una cuenta. Falta validar subida y ranking de extremo a extremo.
   La prueba inicial de Resend sin dominio propio usa `onboarding@resend.dev`
   solo hacia el correo registrado en Resend; no equivale a correo para testers
   arbitrarios. Mantener secretos fuera de repo/chat. La autorización del usuario
   cubre el esquema aislado en el proyecto de producción, no el borrado o la
   modificación de las tablas existentes, cambios de DNS ni costes adicionales.
7. **Cuentas:** el enlace de verificación abre una página de confirmación y
   envía el token por POST tras una acción explícita. El usuario confirmó
   recepción, verificación e inicio de sesión reales; el aviso de registro no
   confirmó la solicitud, y aún falta completar recuperación de acceso.
6. **Prueba secundaria:** #43 requiere un segundo Windows y preservar la
   partida actual. Ningún agente puede declarar restore listo solo con
   simulaciones o un test headless.

## Reglas de ejecución para agentes

- Cada ticket comienza leyendo cuerpo, comentarios, padre, dependencias y
  decisiones vigentes; revisar también este roadmap y el estado del worktree.
- Mantener cambios enfocados. No reescribir datos/partidas ni cambiar
  decisiones aprobadas. Modificar issues solo con autorización explícita y
  mantener su cuerpo y dependencias coherentes. No guardar secretos reales
  en archivos, comandos visibles, logs o pruebas.
- No cerrar una fase por existencia de código: ejecutar pruebas del contrato,
  registrar resultado exacto y verificar criterios de salida de esa fase.
- Separar evidencia local, staging y producción. No afirmar que un proveedor,
  correo, respaldo o build está activo sin verificación actual autorizada.
- Reportar al completar cada hito: objetivo, decisiones, archivos, tests,
  aceptación satisfecha/bloqueada, riesgos y tareas manuales pendientes.
- No hacer commit, push, merge, migración remota, deploy ni activar restore sin
  autorización expresa.
