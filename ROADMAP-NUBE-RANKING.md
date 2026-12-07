# Roadmap: partidas en la nube y ranking

Estado analizado: 5 de diciembre de 2026. Este documento organiza el trabajo;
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
| Infraestructura | #9 y #16 aprueban Render Free, Supabase PostgreSQL y Resend HTTPS. Se documentó una configuración de **staging** con Heroku; no se ha aprobado con ello cambiar la arquitectura de producción. No se verificaron en esta auditoría estado, despliegue ni configuración actuales de esos servicios. |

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

### Interfaces HTTP: aprobado frente a implementación

La [decisión #8](https://github.com/JuanciscoPacketTracer/dungeon-critters/issues/8#issuecomment-6789398163)
especifica API HTTPS JSON bajo `/v1`, errores `application/problem+json`,
cursores opacos y recursos de cuenta, `/saves` y `/leaderboard`. El historial,
descarga y ranking **no deben considerarse disponibles** hasta implementarlos
y probarlos. Ranking público no necesita autenticación; partidas sí requieren
sesión, correo verificado y comprobación de propiedad.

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
- Probar exportación y reconstrucción sintéticas, `nil` y `false`, referencias
  compartidas, campos perdidos, datos incompatibles y fallos tardíos. No
  abrir la prueba a testers hasta completar los códecs exigidos por #32.

**Salida:** documento de partida completo para la instalación compatible,
esquema cerrado validado por cliente y servidor y round-trip sin pérdida.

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
- El usuario ejecutó previamente PostgreSQL local temporal: **8 pruebas,
  83 aserciones, 0 fallos, 0 errores y 0 omisiones**. Esa ejecución fue
  anterior a la persistencia nueva de pendientes; no prueba su integración
  con PostgreSQL. Se probó un round-trip sintético del store con Ruby PSDK.
- No se ha demostrado el flujo completo desde el juego ni la restauración
  real en otro equipo. El códec parcial no es una copia completa.
- La persistencia local de pendientes no cifra el contenido y no garantiza
  ACL privada en Windows ni durabilidad ante corte eléctrico o uso en
  sistemas de archivos remotos. Se debe evaluar antes de uso real.
- No hay evidencia en esta auditoría de migración, despliegue o respaldo
  alojado reciente. El destino exacto de la base de staging y un respaldo
  recuperable siguen por verificar; staging se pospuso.
- El criterio completo de #45 requiere su ejecución Ruby 3.0 y pruebas
  manuales; sintaxis o una prueba aislada en Ruby PSDK no las sustituyen.

## Siguiente trabajo recomendado

Revisar y completar los criterios abiertos de **#23, #26, #28 y #27** sobre
una base reproducible, preservando la demostración local de #34. Después
cerrar formalmente los bloqueos de #34 y continuar con #29–#32. La
reconciliación de contratos y la elección de infraestructura requieren una
decisión autorizada si cambian lo aprobado; el despliegue y los datos reales
permanecen fuera del trabajo local hasta cumplir sus puertas.
