> **ARCHIVADO — enfoque de snapshot JSON estructurado.** Se conserva como
> referencia histórica y alternativa futura; no es el plan activo. El roadmap
> vigente es [`../../ROADMAP-NUBE-RANKING.md`](../../ROADMAP-NUBE-RANKING.md).
> Sus fechas, worktrees y servicios describen evidencia histórica y requieren
> verificación antes de reutilizarse.

# Roadmap anterior: partidas en la nube y ranking

Estado de los worktrees: informe del 6 de diciembre de 2026. Incidencias clave
consultadas en GitHub el 7 de diciembre de 2026. Evidencia de servicios y
prototipos: informes y pruebas del 22 al 24 de noviembre de 2026; **no se ha
comprobado que sigan vigentes**. Este documento organiza el trabajo;
no modifica la especificación, las dependencias de GitHub ni las decisiones
aprobadas. La fuente de requisitos es la [especificación #9](https://github.com/JuanciscoPacketTracer/dungeon-critters/issues/9),
sus comentarios, incidencias hijas y el [mapa #2](https://github.com/JuanciscoPacketTracer/dungeon-critters/issues/2).
Antes de ejecutar una tarea se deben volver a consultar sus comentarios y
bloqueos en GitHub. Este roadmap actualiza el diagnóstico del
[plan anterior](<plan de desarollo.md>); sus cifras y bases son históricas.

## Destino

1. **Guardar:** desde Windows/PSDK, subir una partida completa y validada de
   una ranura local vinculada explícitamente a un único *cloud slot* de la
   cuenta. Mostrar sincronización solo tras confirmación del servidor.
2. **Cargar:** listar versiones de la cuenta y reconstruir una copia local
   recuperable sin sobrescribir la partida actual. Su activación productiva
   exige la validación en otro dispositivo y decisión expresa de #43.
3. **Ranking:** consultarlo desde el juego sin necesidad de sesión, con
   posición, alias, medallas, especies capturadas, tiempo y fecha. Resaltar
   la propia entrada únicamente cuando se identifique la cuenta.

Juego y guardado son **local-first**: una caída de red o del servidor no
impide jugar. No se fusionan conflictos automáticamente ni se deserializa
`Marshal` recibido de la red. El ranking es casual, no prueba que el progreso
del cliente sea legítimo.

## Estado comprobado y procedencia

| Componente | Evidencia y límites |
| --- | --- |
| Árbol principal | Rama `issue-23-sessions`, commit `c427564`; tiene cambios y partidas del usuario. Su ancestro común con la referencia local `origin/main` es `a9a6657`. No es la misma base que la integración más reciente. |
| Referencia local `origin/main` | Apunta a `a0ecb8b`, también base del worktree de integración. Es una referencia Git local; no se comprobó nuevamente el estado remoto al crear este documento. Código publicado no significa desplegado. |
| Integración aislada | `C:\Users\JUAN2\.copilot\session-state\d9c8d1ec-4bf8-4dbc-8cf9-2f9a0aa751ca\files\hito-0-integration-base`; rama `hito-1-cuenta-staging`, base `a0ecb8b`, con cambios sin commit y cambios ajenos. Es una ubicación de sesión, no una ruta portable ni garantía de publicación. |
| Cuenta | En la integración hay cliente, pantalla, recuperación, perfil y protección DPAPI. El usuario confirmó opciones de Cuenta y Escape en título y pausa; los flujos nuevos, correo real y DPAPI bajo otro usuario aún requieren verificación. #23–#26, #33 y #39 siguen abiertas. |
| Primera subida | En la integración, API y códec de entrenador/equipo, captura confirmada, cliente asíncrono y persistencia explícita de pendientes se han probado con datos sintéticos. No están conectados a sincronización del juego; el códec no cubre toda la partida. #34 sigue abierta. |
| Pendientes | En la integración se conserva el `upload_id` y los bytes entre reinicios, se detecta corrupción y se rechaza reemplazar un pendiente diferente. No se retira automáticamente tras aceptación, no se sigue el padre ni se resuelven conflictos. El archivo está en texto claro y no contiene tokens. |
| Carga y ranking | No hay un flujo completo integrado y validado en esta base. Hay candidatos experimentales en otras copias citadas por el plan anterior; no asumir que sean seguros ni que estén integrados. |
| Infraestructura | #9 y #16 aprueban Render Free, Supabase PostgreSQL y Resend HTTPS. Hubo un **staging** operativo en Heroku/Supabase/Resend y una prueba HTTP parcial; se detalla más abajo. El último estado observado fue el 24 de noviembre y no acredita el estado actual. No se ha aprobado cambiar el destino de producción. |

En el árbol principal `server/lib/dungeon_critters_server.rb` existe
localmente pero está ignorado por la regla `lib/` y no está versionado en
esa rama; no tomarlo como base reproducible. En la integración sí están
versionados `server/lib/dungeon_critters_server.rb` y
`server/lib/save_upload.rb`. No copiar carpetas ni hacer `git add .`; revisar
procedencia y diferencias por archivo. Mantener intactos `Saves/`, cambios
ajenos y datos del proyecto.

La consulta de incidencias se realizó mediante GitHub el 5 de diciembre:
#12–#15 y #21–#22 figuran cerradas; #9, #16 y #23–#45 abiertas. Las
dependencias enumeradas más abajo proceden de los cuerpos de las incidencias;
la relación nativa de bloqueos no se pudo consultar en esta auditoría.

## Arquitectura objetivo

```text
Juego Windows / PSDK
  título y pausa: Cuenta y nube / ranking
  guardado local confirmado -> códecs -> pendiente por cuenta y ranura
  historial -> validación -> reconstrucción aislada -> copia recuperable
                   |
             HTTPS verificado
                   v
API Ruby / Roda / Rack
  cuenta y sesiones | versiones y conflictos | resumen y ranking
            |                         |
            v                         v
  PostgreSQL (Supabase)          Resend HTTPS
  cuentas, sesiones,             verificación y recuperación
  versiones y ranking            mediante worker/outbox
```

El juego nunca recibe credenciales de PostgreSQL ni de Resend. Las sesiones
persistentes se protegen con DPAPI para el usuario Windows; las contraseñas y
tokens no van a la partida, el repositorio ni los registros. La API deriva el
resumen del documento validado; no confía en un resumen enviado por el cliente.

## Mapa de carpetas, archivos y servicios

Rutas relativas a la raíz del repositorio. Los archivos marcados como
«integración» están en el worktree aislado indicado arriba; no asumir que
existan con ese contenido en la rama principal.

| Ruta | Función y trabajo previsto |
| --- | --- |
| [`Game.rb`](Game.rb), [`scripts/psdk_scripts/`](scripts/psdk_scripts/) | Arranque y runtime PSDK; usar el orden real de carga y los ciclos de título, pausa y mapa. Evitar modificaciones innecesarias al motor. |
| [`scripts/00001 LocalSave/00000 ConfirmedLocalSave.rb`](<scripts/00001 LocalSave/00000 ConfirmedLocalSave.rb>) | Guardado local confirmado; en la integración captura opcional estructurada. Asegurar que corresponda a la instantánea confirmada y a un checkpoint seguro. |
| [`scripts/00001 LocalSave/00001 TrainerCodec.rb`](<scripts/00001 LocalSave/00001 TrainerCodec.rb>) | Códec parcial de entrenador, equipo y almacenamiento; ampliar mediante adaptadores explícitos, no tratarlo como partida completa. |
| [`scripts/00001 Online/`](<scripts/00001 Online/>) | Cliente y escena de cuenta. En integración: `00000 ProtectedTokenStore.rb`, `00002 CloudSaveClient.rb` y `00003 PendingSnapshotStore.rb`; faltan integración de sincronización, historial, restauración y ranking. Ubicación concreta de módulos nuevos por decidir al implementarlos. |
| [`Data/configs/save_config.json`](Data/configs/save_config.json), `Saves/` | Configuración local y ubicación habitual de partidas. La ruta efectiva puede variar según el entorno; no leer ni alterar partidas reales sin el procedimiento seguro y autorización necesarios. |
| [`scripts/00000 Plugins/`](<scripts/00000 Plugins/>), [`docs/persistent_state_inventory.json`](docs/persistent_state_inventory.json) | Inventariar estado persistente y adaptadores de plugins, en especial Crafting y tamaños/alfa. El inventario debe actualizarse con evidencia. |
| [`server/config.ru`](server/config.ru), `server/lib/` | Entrada de la API. En integración: `dungeon_critters_server.rb` contiene cuenta/perfil y `save_upload.rb` la subida parcial; ampliar backend, historial, conflictos y ranking manteniendo autorización. |
| `server/db/` | En integración existen `001_sessions.sql`, `002_outbox_retry_state.sql`, `003_password_recovery.sql`, `20261119_34_cloud_save_versions.sql` y `20261120_25_public_profiles.sql`. Las migraciones nuevas y su orden requieren pruebas aisladas y revisión antes de aplicarse. |
| `server/bin/outbox_worker.rb`, `Procfile`, `Gemfile` | En integración: worker de correo y procesos web/worker para staging; dependencias del servidor separadas conceptualmente del Ruby embebido PSDK. |
| [`test/`](test/), `test/online/`, `test/persistence/`, `test/server*` | Pruebas headless, transportes controlados, códecs, Rack y PostgreSQL. La integración tiene además pruebas específicas de subida y PostgreSQL. |
| [`Dockerfile.ruby-3.0`](Dockerfile.ruby-3.0), `.github/workflows/` | Verificación Ruby 3.0 exigida por #45 y CI. En el árbol principal el Dockerfile solo copia `test/`, inventario y `LocalSave/`; revisar su cobertura y dependencias antes de afirmar que valida el cliente completo. La integración incluye `postgres-save-store.yml`. |
| [`scripts/operations/export-database.sh`](scripts/operations/export-database.sh), [`docs/operacion-prueba-gratuita.md`](docs/operacion-prueba-gratuita.md) | Respaldo y recuperación operativa; copias y secretos fuera del repositorio, con ensayo real en base temporal. |
| `docs/heroku-staging.md`, `docs/cloud-save-upload-contract.md` | Documentación de la integración, no presente en esta rama principal: staging observado y contrato parcial de subida. Verificarla en la base seleccionada antes de desplegar. |

## Staging conocido: Heroku, Supabase y Resend

Este apartado conserva evidencia de la sesión anterior, **no una verificación
actual**. Identificar propietario, entorno, costes, credenciales y permisos
antes de reutilizarlo. No confundir Heroku de staging con Render Free aprobado
por #9/#16; cambiar el destino de producción requiere decisión explícita.

### Heroku: API y worker

- La app de staging se denominó `dungeon-critters-service`; su URL observada
  fue `https://dungeon-critters-service-75d0ac211954.herokuapp.com`. Confirmar
  que sigue siendo el entorno correcto antes de enviar datos o credenciales.
- El 24 de noviembre el release `v17` desplegó el commit de paquete backend
  `60ff4b8bc5b5675cf01f470d7f92c5fc2b9cb286`; `v18` configuró los dos
  catálogos. `web` y `worker` Basic estaban `up`, y
  `GET /v1/leaderboard?limit=1` respondió HTTP 200. No se comprobó una
  subida cloud compuesta en ese despliegue. El `200` no demuestra que existan
  filas ni que la UI del juego funcione.
- La publicación usó un paquete separado de 25 archivos con manifiesto
  externo y excluyó `Saves/`, datos del juego y secretos. Su commit es
  descendiente del paquete anterior `8ab46600ed266db51fd6f77eb5ec77339d6cf6cb`;
  no es el commit de la base GitHub `533e91a` ni demuestra que los cambios
  locales estén integrados en `origin/main`. El paquete se probó localmente
  con PostgreSQL desechable y hashes; volver a comparar cualquier artefacto
  antes de reutilizar esa evidencia.
- La app ejecutaba procesos separados: web con Puma/Rack y worker con
  `server/bin/outbox_worker.rb`. El estado `up` no demuestra entrega de correo.
  Los dynos Basic pueden generar costes: consultar facturación y escalado
  actuales; detenerlos o modificarlos solo con autorización.
- El release anterior `v14` pudo incluir archivos versionados de `Saves/`.
  Subir otro paquete **no demuestra** que esos datos se hayan eliminado del
  release, slug, historial o copias. Investigar alcance y retención con un
  procedimiento autorizado, sin descargar, exponer ni borrar partidas a
  ciegas; evaluar la respuesta de privacidad correspondiente.
- Antes de publicar: revisar rama remota y árbol exacto, manifiesto y
  exclusiones; identificar release y configuración recuperables, probar el
  paquete y confirmar autorización. Evitar force push. Un rollback de Heroku
  puede cambiar también variables de configuración y no revierte datos de
  PostgreSQL: evaluar sus efectos antes de ejecutarlo.

### Supabase: PostgreSQL privado

- Supabase se utilizó exclusivamente como PostgreSQL, sin Supabase Auth y con
  Data API desactivada según la comprobación anterior. El juego llama a la API
  Ruby; nunca recibe `DATABASE_URL` ni credenciales de base de datos.
- El staging anterior tenía las cuatro migraciones `001_sessions.sql`,
  `002_outbox_retry_state.sql`, `20261119_34_cloud_save_versions.sql` y
  `20261120_25_public_profiles.sql` aplicadas. Esto **no confirma** la
  aplicación de `003_password_recovery.sql`, presente en otra integración.
  Comprobar migraciones, esquema y compatibilidad sin volver a aplicarlas
  ciegamente; una migración nueva requiere respaldo, prueba aislada y
  autorización.
- Se verificó un rol privado de aplicación sin `BYPASSRLS`, políticas RLS
  para ese rol y ausencia de DML efectivo para `anon`/`authenticated`.
  Esas políticas no constituyen por sí mismas aislamiento por jugador:
  la API debe imponer propiedad de cuenta y ranura en cada operación.
- La conexión observada usaba session pooler y TLS `verify-full` con
  `server/certs/supabase-root.crt`; se ensayó una escritura sintética con
  rollback. Esta CA corresponde a la conexión PostgreSQL, **no** al HTTPS
  del juego hacia Heroku. No imprimir ni pasar contraseñas o URLs de conexión
  en comandos visibles, logs o conversaciones.
- Queda pendiente demostrar un respaldo cifrado externo y su restauración en
  una base temporal, verificar retención y registrar resultados (#16). No se
  ha demostrado un respaldo recuperable del staging real.

### Resend: verificación y recuperación por outbox

- El backend enviaba correo mediante API HTTPS de Resend desde un worker y
  outbox. Comprobar reintentos, entrega y diagnóstico sin imprimir claves,
  direcciones completas, enlaces ni tokens.
- Se usó `onboarding@resend.dev`: el remitente de prueba limita la entrega a
  la dirección autorizada por la cuenta de Resend. Para testers con otros
  correos se necesita un dominio propio verificado **y un remitente de ese
  dominio**. No registrar dominios, cambiar DNS ni configurar un remitente sin
  autorización.
- Se informó una prueba de registro, correo, verificación y login en staging
  anterior. No demuestra recuperación de contraseña en la base actual ni que
  una cuenta de prueba dedicada exista. El registro responde genéricamente
  también para direcciones existentes; no utilizarlo para identificar cuentas.
  #9 exige tokens de 30 minutos; una implementación previa reportó 24 horas:
  reconciliar código, despliegue y criterio aprobado antes de aceptación.

### Configuración y comprobaciones

En Heroku se informaron `DATABASE_URL`, `PUBLIC_API_URL`,
`RACK_ENV=production`, `VERIFICATION_TOKEN_SECRETS`,
`VERIFICATION_TOKEN_KEY_VERSION`, `RESEND_API_KEY`, `RESEND_FROM_EMAIL`,
`SAVE_REFERENCE_CATALOG_JSON` y `CLOUD_STATE_CATALOG_JSON`. En `v18` se
configuraron los catálogos de especies, formas, objetos y otros identificadores
generados desde datos versionados del juego; confirmar hashes, versión y
compatibilidad antes de otra prueba. No suponer que la configuración actual
coincide ni imprimir valores para comprobarla.

El cliente exige HTTPS y validación de CA **y hostname**. Ruby PSDK 3.0.6
verificó TLS al hostname de staging con un bundle público descargado desde
cURL; el `HEAD /` devolvió 400, que confirma una respuesta HTTP pero no un
endpoint funcional. Usar un bundle público vigente y confiable, sin
`VERIFY_NONE`, y verificarlo en el runtime distribuido.

Para un smoke real se necesita una cuenta **verificada y dedicada**, con
autorización expresa: el flujo cambia el alias y crea una versión y entrada
de ranking persistentes. No usar una cuenta habitual ni repetir un smoke
después de error sin investigar sus efectos parciales. Un script inicial del
smoke no activaba TLS; se informó una corrección y revisión locales, no una
ejecución satisfactoria en staging. No habilitar restauración solo para la
prueba de subida/ranking.

### Interfaces HTTP: aprobado frente a implementación

La [decisión #8](https://github.com/JuanciscoPacketTracer/dungeon-critters/issues/8#issuecomment-6789398163)
especifica API HTTPS JSON bajo `/v1`, errores `application/problem+json`,
cursores opacos y recursos de cuenta, `/saves` y `/leaderboard`. En la base
local del 6 de diciembre no se acreditó un recorrido integrado de historial,
descarga y ranking. En el staging anterior sí se desplegaron endpoints
experimentales de descarga y ranking, sujetos a sus banderas y límites; no
presuponer disponibilidad actual ni conformidad con #8. Ranking público no
necesita autenticación; partidas sí requieren sesión, correo verificado y
comprobación de propiedad.

En la integración actual están implementadas rutas de cuenta bajo
`/v1/accounts`, sesiones bajo `/v1/sessions`, `GET/PUT /v1/profile` y
`POST /v1/saves/:slot/versions`. La subida usa JSON UTF-8 exacto y cabeceras
`Upload-Id`, `Parent-Version-Id`, `Payload-SHA256`,
`Codec-Schema-Version`, `Game-Version` y `PSDK-Version`; límite actual de
payload: 10 MiB. El SHA-256 se calcula sobre los bytes recibidos.

**Discrepancia que resolver antes de declarar conformidad:** #8 describe
rutas `/auth/*`, `/me/profile`, respuesta `201` para aceptación y `409` para
conflicto; la implementación parcial utiliza los nombres anteriores y
devuelve estados `accepted`/`conflict` en una respuesta exitosa. El contrato
local documenta esas elecciones, pero no demuestra que se haya aprobado un
cambio de #8. Comparar decisiones y consumidores; solicitar autorización si
se requiere cambiar el contrato aprobado. No inventar rutas definitivas para
historial, descarga, resolución o ranking.

## Dependencias y orden

Los números son incidencias, no fechas. `A → B` significa que B necesita A.
El orden es una propuesta de ejecución; los bloqueos oficiales prevalecen.

Las incidencias clave #2, #9, #16, #23, #25 y #27–#45 seguían abiertas en la
consulta del 7 de diciembre; #8 seguía cerrada. Es una fotografía de GitHub,
no una prueba de que los worktrees locales coincidan con el repositorio.

```text
#21 y #22 (cerradas)
  ├─> #23 ─> #24, #25, #26 ─> #33 y #39
  └─> #28 ─┐
      #26 ─┴─> #34 primera subida parcial
                   ├─> #29, #30 (también requieren #27)
                   ├─> #31, #32
                   ├─> #36 (requiere #28 y #32)
                   └─> #35 (requiere #28–#32)
#35 + #36 + #34 ─> #37 ─> #40 y #41
#25 + #32 + #36 + #37 ─> #38 ─> #42
#41 y demás requisitos de #43 ─> prueba humana y decisión de restore
#16 + #43 + #44 + demás requisitos de #45 ─> verificación final
```

Además, #40 requiere #26, #34, #35 y #37; #41 requiere #26, #35, #36
y #37; #42 requiere #25, #37 y #38. #39 requiere #24–#26 y #33.
#44 depende de las piezas de cuenta, códecs, subida, descarga, resumen,
conflictos y ranking detalladas en su incidencia. #43 y #45 contienen listas
completas adicionales: consultar sus cuerpos antes de cerrarlas. #33 no
bloquea la entrega inicial de #34, pero sí la pantalla #39.

La primera subida de #34 usa el códec parcial de #28 **antes** de ampliar el
esquema con #29–#32: exigir una partida completa antes de #34 crearía una
dependencia circular. La subida del objetivo final sí requiere todos los
adaptadores y verificaciones necesarios para una partida completa.

## Hitos de implementación

### 0. Base reproducible y reconciliación

**Entrada:** estado anterior y decisiones de #2, #8 y #9.

- Comparar por archivo `a0ecb8b`, el árbol principal y la integración aislada;
  conservar sus cambios no publicados y las partidas del usuario. Seleccionar
  base y candidatos con procedencia, incluyendo los archivos ignorados.
- Contrastar implementación y criterios de #23–#28 y #33–#34; revisar #49
  como candidato para #27 sin asumir que una PR abierta satisface el ticket.
- Resolver la divergencia del contrato HTTP y de Render/Heroku por el proceso
  de decisiones aplicable. No alterar especificaciones ni desplegar sin
  autorización.

**Salida:** base reproducible, inventario de cambios y decisiones pendientes
documentados. El trabajo sintético actual es una demostración, no un hito de
producto terminado.

### 1. Cuenta y primera subida parcial

**Dependencias:** #21/#22 cerradas; completar #23, #26 y #28 antes de #34.
Avanzar #24, #25, #33 y #39 en paralelo respetando sus bloqueos.

- Completar registro, verificación, login, renovación, cierre, recuperación,
  perfil y alias; mantener HTTPS verificado y el juego sin bloqueo.
- Verificar aislamiento, correo sin verificar, rotación y revocación, DPAPI
  por usuario, errores explícitos y navegación real en título y pausa.
- Terminar #34 con identidad estable por cuenta y ranura, instantánea local
  confirmada, hash y `upload_id`, idempotencia y respuesta inequívoca. La
  demostración headless/API debe preceder a las pantallas de sincronización.
- Distinguir lo probado localmente de lo integrado o desplegado; no anunciar
  una copia completa con el códec parcial.

**Salida:** criterios oficiales de cuenta y primera subida verificados con
datos sintéticos y evidencia de servidor. Ninguna incidencia se cierra
automáticamente por existir código o una prueba parcial.

#### Demo temprana: ranking y subida parcial

Este corte de demostración puede avanzar en paralelo con los hitos 1–2 y no
sustituye los criterios de #34, #38, #40, #42 o #45:

1. Reconciliar el cliente de la base elegida con el backend desplegado y
   comprobar su contrato y catálogos; corregir el menú y la entrada de texto
   antes de pedir credenciales. En una prueba gráfica aislada anterior el
   login aparecía con etiqueta/icono incorrectos y `Shift+2` para `@`
   cerraba la escena. El ranking no se verificó visualmente.
2. Con una copia aislada del proyecto **y runtime**, revisar rutas efectivas
   y sin acceso a partidas existentes; ejecutar el juego con datos
   sintéticos. Probar ranking público con CA y hostname verificados, lista
   vacía y errores. Un preflight offline no demuestra el aislamiento de
   todos los plugins.
3. Solo con una cuenta verificada y dedicada, y autorización para datos
   persistentes y alias público, probar login, guardado sintético confirmado,
   upload y ranking. Distinguir `accepted` de `conflict`, registrar solo
   resultados y request IDs sin datos sensibles y comprobar qué quedó
   persistido antes de reintentar un fallo.
4. Presentar la salida como **estado parcial**, no como respaldo completo.
   La demo no habilita restore productivo ni demuestra su seguridad.

### 2. Contrato completo de partida

**Dependencias:** #27, #28 y la primera entrega #34; después #29–#32.

- Inventariar y versionar entrenador, equipo, almacenamiento, inventario,
  Bestiario, misiones, switches, variables, self-switches, mapa/eventos,
  Crafting y otros campos necesarios del juego y plugins instalados.
- Conservar `alpha`, `height_scalar` y `weight_scalar`; Crafting usa lista
  permitida y booleanos explícitos. Según el comentario aprobado de #9,
  bloquear `self-variables`, `user-data`, `nuzlocke-state` y `berry-state`
  cuando contengan datos no predeterminados; #27 debe demostrar qué es
  predeterminado. Descartar los estados transitorios allí identificados.
- Definir checkpoint seguro, restauración de identidades compartidas,
  catálogos y compatibilidad exacta juego/PSDK/formato/plugins. Rechazar
  claves desconocidas, tipos, tamaños o versiones incompatibles; nunca usar
  `Marshal` no confiable como formato de red.
- Componer y revisar también dinero, PP actuales y máximos, estados alterados,
  entorno y otros datos del inventario. Los prototipos de mundo y suplemento
  no acreditan todavía identidad compartida ni cobertura de una partida
  completa. Distinguir estado transitorio descartable según #9 de datos
  persistentes requeridos; no exigir serializar ciegamente todo el runtime.
- Probar exportación y reconstrucción sintéticas, `nil` y `false`, referencias
  compartidas, campos perdidos, datos incompatibles y fallos tardíos. No
  abrir la prueba a testers hasta completar los códecs exigidos por #32.

**Salida:** documento de partida completo para la instalación compatible,
esquema cerrado validado por cliente y servidor y round-trip sin pérdida de
estado persistente admitido. Según #9, valores no predeterminados de campos
que deben bloquearse producen error, no una copia presentada como completa.

### 3. Guardar desde el juego

**Dependencias:** Hitos 1 y 2; #34 y componentes de UI #39/#40.
La finalización oficial de #40 también depende de #35 y #37.

- Integrar captura al confirmar el guardado local, vinculación explícita
  cuenta/ranura, persistencia por ranura y transporte no bloqueante.
- Seguir el `parent_version_id` confirmado y conservar `upload_id`, bytes y
  metadatos cuando el resultado de un envío sea incierto. Cumplir #9: una
  captura posterior sustituye solo el pendiente **aún no enviado** de la
  misma ranura; no perder una operación enviada o en conflicto.
- Gestionar estados `sincronizado`, `pendiente`, `conflicto` y `error`;
  reintentos limitados y manuales, autenticación e incompatibilidad explícitas.
  Retirar un pendiente solo mediante confirmación y transición segura.
- Probar primera y segunda subida, reinicio, respuesta perdida, duplicación,
  carga diferente con igual ID, desconexión, concurrencia, errores y cuentas
  distintas. El guardado local debe seguir disponible en todos los casos.

**Salida:** partida completa enviada desde el juego a una API de prueba,
confirmada por servidor, con evidencia de aislamiento y ausencia de pérdida.

### 4. Historial, carga y conflictos

**Dependencias:** #35 después de #28–#32 y #34; #36 después de #28, #32
y #34; #37 después de #34–#36; interfaces #40 y #41 después de sus bloqueos.

- Implementar historial paginado, descarga y retención: últimas diez versiones
  confirmadas durante 90 días por ranura, con ramas de conflicto según #9.
  Validar identidad, tamaño, hash y compatibilidad antes de reconstruir.
- Reconstruir en aislamiento y publicar solo una copia local recuperable tras
  validar el grafo completo. Probar rollback, errores tardíos, falta de espacio
  y preservación de la partida existente.
- Evaluar construcción candidata desde el título, con restauración de globals,
  efectos externos y datos compartidos ante fallos de setup **y publicación**.
  Los arneses actuales usan algunas clases PSDK reales y también sustituciones;
  no prueban aún followers gráficos, todos los intérpretes, MapLinker, audio,
  texto y hooks reales. No promover esos arneses a ruta productiva sin pruebas
  de ciclo de vida y aislamiento.
- Mostrar ambas ramas y permitir resolución explícita; un conflicto pausa
  solo su ranura, no sobrescribe la vigente ni entra en el ranking.
- Mantener `remote_restore_enabled=false` por defecto. #35 prueba ambos
  estados; #43 exige segundo dispositivo Windows y una decisión registrada
  antes de activarlo para uso productivo.

**Salida:** carga segura demostrada con cuentas y partidas sintéticas;
activación real condicionada a #43 y a la decisión del responsable.

### 5. Ranking desde el juego

**Dependencias:** #25, #32, #36 y #37 → #38 → #42.

- El servidor deriva medallas, capturas y tiempo del documento validado.
  Orden: medallas descendentes, capturas descendentes, tiempo ascendente;
  desempate por fecha de aceptación y luego ID de cuenta. Conservar el primer
  resultado aceptado cuando una misma cuenta repite la misma marca.
- Persistir el mejor resultado histórico por cuenta incluso después de subir
  un resultado peor o podar versiones; excluir conflictos y rechazos.
- La implementación experimental de staging deriva resultados de versiones
  aceptadas almacenadas; verificar su comportamiento cuando las versiones se
  poden o cambien, y añadir persistencia durable del mejor resultado si hace
  falta. No asumir que una tabla de versiones equivale a historial permanente.
- Exponer únicamente la entrada pública mínima, con paginación por cursor
  consistente y límites; nunca publicar correo, ranura, ID interno ni partida.
- En el juego mostrar carga, lista, paginación, vacío y errores sin bloquear;
  consulta pública sin sesión y resaltado propio solo con identidad verificada.

**Salida:** ranking consultable desde el juego con pruebas de orden, empates,
cuentas, retención, privacidad, navegación y fallos de red.

### 6. Operación y aceptación final

**Dependencias:** #16, #43, #44 y #45; #45 depende de todos los bloques
identificados en su incidencia.

- Verificar destino de staging y su separación de producción. Antes de
  migraciones: respaldo cifrado externo, verificación y restauración en base
  temporal; plan de reversión y autorización para cada acción remota.
- Confirmar API web y worker/outbox, TLS PostgreSQL, catálogo, límites,
  secretos fuera del repositorio, métricas y redacción de logs. Decidir la
  visibilidad y protección de `GET /health` según #16.
- El remitente de pruebas `onboarding@resend.dev` está limitado al correo de
  la cuenta Resend. Para envío a testers arbitrarios se necesita el dominio
  verificado requerido por #23/#45; no registrar dominio ni cambiar DNS sin
  autorización.
- Ejecutar la suite de #45 con Ruby 3.0 en contenedor, contratos HTTP,
  PostgreSQL real aislado, concurrencia, red, corrupción, seguridad y
  recuperación. Probar HTTPS con Ruby PSDK de 32 bits, DPAPI y UI en Windows.
- Con una cuenta y partida de prueba, verificar en otro dispositivo carga y
  preservación de la partida actual; registrar límites y decisión de activar
  o mantener desactivado el restore. Completar pruebas de los tres recorridos.

**Salida:** #45 satisfecha con evidencias reproducibles y decisión operativa
documentada. No declarar terminado por un despliegue o por pruebas headless.

## Evidencia disponible y riesgos

- Última suite headless de la integración, comunicada en la sesión anterior:
  **231 pruebas, 1278 aserciones, 0 fallos, 0 errores y 25 omisiones**.
  Las omisiones corresponden a configuración de PostgreSQL/TLS ausente.
- En un prototipo aislado posterior, la suite completa pasó con **244 pruebas,
  1299 aserciones, 0 fallos, 0 errores y 25 omisiones**. También pasó una
  prueba de carga de los módulos con Ruby PSDK 3.0.6, y el inventario JSON
  validó. Durante la suite se imprimió un error interno del servidor pese al
  resultado verde; falta determinar si es ruido esperado. Estos resultados no
  prueban integración gráfica, transporte real ni compatibilidad de una
  partida completa, y no deben atribuirse a esta rama.
- El usuario ejecutó previamente PostgreSQL local temporal: **8 pruebas,
  83 aserciones, 0 fallos, 0 errores y 0 omisiones**. Esa ejecución fue
  anterior a la persistencia nueva de pendientes; no prueba su integración
  con PostgreSQL. Se probó un round-trip sintético del store con Ruby PSDK.
- Hay dos resultados de inspección de partidas que no se pueden combinar:
  el inventario documenta una auditoría de seis partidas disponibles y bayas
  activas; la ejecución posterior comunicada por el usuario informa seis
  partidas principales, cero inspeccionadas y seis no disponibles, por lo que
  variables propias, datos de usuario, Nuzlocke y bayas quedaron sin
  determinar. Debe repetirse la inspección sobre la ubicación y el conjunto
  de partidas que realmente se usarán, sin exponer valores ni nombres.
- No se ha demostrado el flujo completo desde el juego ni la restauración
  real en otro equipo. El códec parcial no es una copia completa.
- La persistencia local de pendientes no cifra el contenido y no garantiza
  ACL privada en Windows ni durabilidad ante corte eléctrico o uso en
  sistemas de archivos remotos. Se debe evaluar antes de uso real.
- Existe evidencia comunicada de migraciones y despliegue de staging hasta
  `v18`, descrita arriba. No demuestra el estado actual ni un respaldo
  alojado recuperable; volver a verificar sin exponer secretos.
- En la prueba gráfica aislada comunicada por el usuario el juego abrió y
  no mostró partidas existentes. Login tenía un conflicto de etiqueta/iconos
  y `Shift+2` cerraba la entrada de texto. Se informó una corrección candidata
  del menú en otra copia, sin validación gráfica final; no darla por
  incorporada a la integración del 6 de diciembre.
- Los worktrees experimentales de mapa y suplemento posteriores al staging
  probaron partes de PSDK real con datos sintéticos, junto con dobles. Hubo
  revisiones y correcciones de rollback, duplicados JSON, borrados por mapa e
  identidades compartidas; no acreditan el grafo completo ni su integración.
  Los fallos de mapa observados en una copia anterior del suplemento no deben
  atribuirse automáticamente a la copia de mapa corregida: contrastar hashes.
- El criterio completo de #45 requiere su ejecución Ruby 3.0 y pruebas
  manuales; sintaxis o una prueba aislada en Ruby PSDK no las sustituyen.

## Bloqueos y cómo resolverlos

Estos bloqueos explican por qué los tres objetivos todavía no se pueden
declarar completos. Salvo las decisiones de contrato y las pruebas manuales
protegidas por aprobación, son trabajo técnico pendiente, no imposibilidades
intrínsecas. Los prototipos citados están aislados y no equivalen a código
integrado en esta rama.

| Bloqueo | Objetivos afectados y evidencia | Vía de resolución o límite |
| --- | --- | --- |
| Base de integración no seleccionada | Guardar, cargar y ranking. El código de cuenta/API de la integración descrita arriba y los códecs/cliente probados después provienen de worktrees y bases distintas; no forman una entrega reproducible en esta rama. | Elegir y registrar una base reproducible; comparar los cambios por archivo, integrar solo los revisados y ejecutar CI sobre esa base. No copiar carpetas completas ni asumir que código local no versionado está disponible. |
| Partidas de referencia inaccesibles y resultados discordantes | Principalmente guardar y cargar. La auditoría anterior encontró seis partidas inspeccionables y bayas no predeterminadas; el resultado posterior del usuario encontró seis inaccesibles y no pudo determinar ese estado. Sin un conjunto de referencia accesible no se puede certificar cobertura ni pérdida cero. | Repetir el inspector de solo lectura contra la ruta efectiva de los guardados elegidos y el runtime compatible. Aclarar por qué no están disponibles; si no se pueden inspeccionar, obtener una partida de prueba generada/exportada de forma segura. No adivinar ni omitir estado desconocido; mantenerlo rechazado hasta caracterizarlo. |
| Esquema de partida incompleto y sin códec compuesto | Guardar y cargar. El prototipo cubre algunos campos (switches, variables, self-switches, parte del mapa y bayas), pero no compone una partida completa con entrenador, equipo/almacenamiento, inventario, Bestiario, misiones, plugins y metadatos compatibles. El cliente no debe presentar ese snapshot parcial como copia completa. | Cerrar el inventario con partidas inspeccionables; implementar adaptadores versionados para todo campo persistente requerido, incluyendo bayas activas y plugins instalados; componer un esquema cerrado con catálogos y referencias validadas. Rechazar explícitamente tipos/campos no soportados y probar round-trip y fallos tardíos antes de habilitar el flujo completo. |
| Catálogos PSDK y compatibilidad de mapa | Guardar y cargar. Un builder de otra integración construyó catálogos de criaturas, formas, objetos y misiones y se contrastó con el servidor en pruebas sintéticas; no demuestra que esa implementación esté integrada en la base actual ni que cubra mapas/eventos. | Comparar código, datos y hashes del cliente y servidor elegidos; verificar las APIs reales del runtime distribuido y añadir validación de mapas y eventos. No sustituir catálogos ausentes por listas vacías ni aceptar IDs sin validar. |
| Persistencia de eventos borrados no integrada | Guardar y cargar (#30). Un arnés posterior encontró y utilizó `PFM::Environment#@deleted_events`, y probó filtrado sintético por mapa/evento con clases PSDK reales. Eso no demuestra que el ledger esté integrado en esta base ni cubra todos los plugins, mapas enlazados o efectos gráficos. | Reconciliar evidencia e inventario; incorporar el ledger real si cumple la decisión aprobada y probar captura, reconstrucción, mapa correcto, errores y compatibilidad. Si algún borrado es transitorio o no está representado, documentar y resolver explícitamente su semántica. No afirmar que #30 está cubierto por el arnés aislado. |
| Captura y subida no conectadas al ciclo real del juego | Guardar. El prototipo captura tras un guardado local confirmado y mantiene el snapshot ante conflicto/error, pero el proveedor real de estado, transporte HTTPS, autenticación, `upload_id` y versión padre se inyectan; no se ha probado el recorrido desde una partida real. Tampoco se verificó estado durable de cuenta/ranura, padre confirmado y reintentos tras reinicios en ese prototipo. | Conectar captura al checkpoint seguro del PSDK; persistir de forma segura la asociación cuenta/ranura, operación pendiente y padre confirmado; integrar HTTPS verificado y errores/reintentos limitados. Probar respuesta perdida, duplicación, reinicio, conflicto, desconexión y dos cuentas sin bloquear el guardado local. |
| Contrato HTTP e infraestructura no reconciliados | Guardar, cargar y ranking. La API parcial documentada no coincide plenamente con rutas/códigos de la decisión #8; además, Render es el destino aprobado mientras el staging observado usa Heroku. No se debe integrar contra un contrato o destino cuya autoridad no esté clara. | Comparar consumidores y decisión aprobada; obtener autorización y actualizar el contrato por el proceso establecido si hace falta cambiarlo. Verificar el destino de staging y sus límites antes de configurar o desplegar. No usar credenciales reales, aplicar migraciones remotas ni desplegar sin aprobación. |
| Carga/restauración no implementada ni validada en segundo dispositivo | Cargar. No existe aún el recorrido completo de historial, descarga, validación y reconstrucción aislada en esta base. Restaurar sobre la partida actual sin una copia recuperable sería riesgoso; #43 exige prueba en otro dispositivo y decisión expresa antes de activación productiva. | Implementar historial/descarga conforme a #8, validar hash, tamaño, esquema y compatibilidad, reconstruir en staging y publicar una copia local recuperable solo tras validación completa. Probar rollback y preservación de la partida existente en un segundo Windows. Mantener `remote_restore_enabled=false` hasta completar #43 y registrar la decisión. |
| Ranking no implementado de extremo a extremo | Ranking. No hay un endpoint y una pantalla integrados y probados desde el juego en esta base; la fuente debe derivarse en el servidor desde una partida validada, no confiar en cifras reportadas libremente por el cliente. | Tras cerrar el esquema y los bloqueos de #25/#32/#36/#37, implementar almacenamiento del mejor resultado, orden/desempates, exclusión de conflictos, paginación y respuesta pública mínima según #8. Conectar la UI no bloqueante y probar privacidad, cuenta propia, vacío, errores y red sin sesión. |
| Puertas operativas y verificaciones manuales pendientes | Los tres objetivos en staging/aceptación final. Hay evidencia histórica de despliegue, TLS y PostgreSQL, pero no de estado actual ni respaldo recuperable; el remitente de Resend de prueba no cubre destinatarios arbitrarios. Las pruebas parciales de Ruby PSDK de 32 bits no completan #45 ni sustituyen DPAPI, UI y dispositivo secundario. | Ejecutar pruebas aisladas y CI primero. Para aceptación final se necesita staging autorizado, configuración de correo aprobada, respaldo restaurable y pruebas manuales en Windows/PSDK objetivo; pedir intervención del responsable solo para credenciales, dominio/DNS, cambios remotos y aprobación de activación. No afirmar estado actual ni aceptación antes de esa evidencia. |

## Siguiente trabajo recomendado

1. Seleccionar una base reproducible y comparar archivos de los candidatos,
   sin sobrescribir cambios ajenos ni `Saves/`; resolver discrepancias de
   contrato HTTP y decisión Render/Heroku por el proceso aprobado.
2. En paralelo, corregir y probar menú, login y ranking del juego en una copia
   aislada. Verificar staging actual y, con autorización y cuenta dedicada,
   demostrar subida **parcial** y ranking; no confundirlo con los hitos finales.
3. Completar #27 y reconciliar evidencia de partidas solo con un conjunto
   sintético o inspección estrictamente autorizada; identificar catálogos,
   estado persistente, referencias y condiciones de bloqueo del contrato.
4. Componer adaptadores y probar round-trip y fallos tardíos con clases PSDK
   reales. Integrar captura, pendientes y subida completa desde el juego.
5. Implementar historial, conflictos y reconstrucción aislada en el título;
   probar carga en un segundo Windows. Mantener el restore productivo cerrado
   hasta cumplir #43 y registrar la decisión. Completar ranking durable y UI.
6. Completar #16/#45: respaldo restaurable, seguridad, Ruby 3.0, PostgreSQL,
   TLS, DPAPI y verificaciones manuales. Credenciales, DNS, despliegues,
   migraciones y activación del restore requieren autorización.
