# Persistencia de datos en la nube: estado del entregable

Entregable solicitado: **18-NOV-2026**. Este documento contrasta los requisitos
9.1–9.6 con el prototipo de la rama `issue-23-sessions`; no certifica que
estén todos cumplidos. El cliente de cuenta, guardados opacos y ranking se
integran en el código fuente del proyecto para ejecutarse con el cargador
normal de PSDK. La nube de esta integración necesita un backend compatible y
configuración local; no se ha desplegado. El contrato y los bloqueos se
mantienen en
[el roadmap del prototipo](https://github.com/JuanciscoPacketTracer/dungeon-critters/blob/issue-23-sessions/ROADMAP-NUBE-RANKING.md)
y en el issue #9.

## Arquitectura y modelo actuales

El juego guarda primero en el equipo. Cuando hay configuración y una sesión
apropiada, envía el archivo nativo y métricas declaradas a una API Ruby por
HTTPS. La API guarda los datos en PostgreSQL remoto de Supabase y sirve el
ranking. El almacenamiento local o la cola no sustituyen a la base remota.
La implementación del prototipo está en
[la API](https://github.com/JuanciscoPacketTracer/dungeon-critters/blob/issue-23-sessions/server/opaque_save_api.rb)
y el [esquema SQL](https://github.com/JuanciscoPacketTracer/dungeon-critters/blob/issue-23-sessions/server/db/002_opaque_saves_and_leaderboard.sql).

```text
users (1) ── (0..1) public_profiles
  │
  ├── (N) cloud_save_slots (1) ── (N) save_versions
  │                                    │
  └── (0..1) leaderboard_entries ──────┘ mejor versión histórica
```

| Información 9.1 | Representación actual | Alcance |
| --- | --- | --- |
| Identificador del jugador | `users.id`; `user_id` en tablas relacionadas | El ranking público no lo expone. |
| Alias | `public_profiles.public_alias` | Asociado a la cuenta, no al entrenador. |
| Identificador de la partida | `save_versions.id` identifica una **versión de guardado**; `user_id` y `slot` identifican la ranura remota. | No hay un identificador de partida finalizada distinto de la versión. |
| Puntuación | `medals`, `species_caught` y `play_time_seconds` | Son tres enteros declarados por el cliente, no una puntuación numérica única verificada. |
| Fecha y hora | `users.created_at` y `save_versions.accepted_at` | Fecha de registro de cuenta y de registro de versión, respectivamente. |
| Nivel alcanzado | No hay columna de nivel en este modelo. | El requisito lo pide cuando aplique; determinar si el juego debe informarlo. |

El modelo adapta la relación sugerida JUGADORES 1:N PARTIDAS a una cuenta con
ranuras y versiones inmutables. Una versión aceptada puede actualizar la única
entrada de ranking de la cuenta; se conserva su mejor resultado histórico.
Los conflictos se conservan como ramas y no reemplazan silenciosamente la
versión vigente. Una versión de guardado no es necesariamente una partida
terminada: se registra al guardar, no al finalizar.

El orden actual es: más medallas, luego más especies capturadas, luego menos
segundos jugados; los empates se resuelven por fecha de aceptación e ID de
cuenta. Las métricas se obtienen del estado local y el servidor no puede
demostrar que correspondan al progreso real.

## Trazabilidad funcional 9.3

| Requisito | Estado | Evidencia y trabajo pendiente |
| --- | --- | --- |
| RF-01: registrar alias o identificar jugador | **Parcial** | Hay cuenta y alias público; el usuario observó registro, verificación e inicio de sesión en staging. Faltan pruebas operativas completas con otros usuarios y correo. |
| RF-02: calcular puntuación según el juego | **Parcial** | Se obtienen medallas, especies y tiempo y se ordenan como tupla. No existe puntuación numérica única ni especificación aceptada que establezca su equivalencia con el requisito académico. |
| RF-03: enviar puntuación al finalizar | **No cumplido** | El envío actual ocurre al guardar, junto al save. Falta definir qué significa finalizar y disparar entonces el registro de resultado, sin alterar sin autorización el contrato de ranking vigente. |
| RF-04: guardar jugador, partida, puntuación y fecha remotamente | **Parcial** | Staging almacena cuenta, versión de guardado, métricas y fecha. No representa todavía el resultado de una partida finalizada ni una puntuación única. |
| RF-05: consultar y mostrar las diez mejores | **Parcial** | La API acepta `limit=10`; la pantalla actual solicita páginas de 20 y el orden corresponde a la tupla descrita. Falta acordar la puntuación y demostrar en el juego un top 10 con suficientes resultados reales. |
| RF-06: recuperar datos al cerrar y abrir | **Parcial** | El usuario comprobó sincronización tras reiniciar y restauración en la copia aislada de staging, incluida carga sin reiniciar. No se validó un paquete final en otro Windows; restore de producto permanece desactivado. |
| RF-07: mensaje comprensible y juego no bloqueado al fallar la conexión | **Parcial** | Existe juego local y estados de error/pendiente; hay pruebas automatizadas y una prueba real de reconexión con sesión activa. La recuperación de sesión tras iniciar offline y las correcciones visuales siguen sin comprobarse en el juego. |
| RF-08: validar antes de almacenar | **Parcial** | La API valida tipos y rangos, alias, tamaño, hash, compatibilidad, autorización e idempotencia. Falta definir y validar cualquier puntuación final nueva; la validez del progreso no puede comprobarse con este diseño. |

## Alternativas tecnológicas 9.4

La alternativa adoptada combina **C** (API REST propia Ruby en Render) con
PostgreSQL remoto de Supabase, parte de **B**. Supabase actúa como base de
datos, no como autenticador de cuentas. Firebase/Firestore (**A**) y otro
servicio autorizado (**D**) son alternativas permitidas, pero no son la
implementación actual. Se eligió esta arquitectura para mantener el guardado
local, controlar el contrato de la API y almacenar los bytes nativos sin
deserializarlos en el servidor.

## Seguridad y calidad 9.5

- No colocar contraseñas, tokens, claves privadas, conexiones de base de datos,
  partidas ni respaldos en el repositorio, documentos, capturas o logs. Hay
  partidas y logs ya versionados en ramas del repositorio público: excluir
  futuros cambios no elimina esa exposición histórica ni las copias ya
  realizadas; su tratamiento requiere decisión explícita.
- HTTPS verificado protege el transporte. La API valida la sesión y la
  propiedad de los saves; el esquema de staging usa políticas RLS. El
  aislamiento y los permisos efectivos deben comprobarse en el despliegue
  elegido, no inferirse solo por existir políticas.
- El backend acepta únicamente enteros en los rangos `0..100` para medallas,
  `0..100000` para especies y `0..2147483647` para segundos. Rechaza negativos,
  valores no enteros y fuera de rango. `upload_id` y el hash de la solicitud
  permiten repetir una subida sin crear otra versión y rechazan reutilizar el
  identificador con datos distintos.
- Los rangos y el hash no impiden modificar el cliente o declarar progreso
  falso. El ranking es casual, no competitivo ni autoritativo. Una puntuación
  verificable requeriría reglas autoritativas y una arquitectura acordada.
- Se muestra un alias público; la cuenta actual también necesita correo para
  verificación y recuperación. Debe justificarse esa recogida, limitar acceso
  y retención, y evitar que el correo aparezca en el ranking o la evidencia.
- El save usa `Marshal`: un archivo remoto malicioso puede ejecutar código
  Ruby al cargarlo. HTTPS y SHA-256 no eliminan ese riesgo. Restore está
  desactivado en producto; su excepción de prueba es solo para staging.

## Evidencia obligatoria 9.6

| Evidencia | Estado verificable | Pendiente |
| --- | --- | --- |
| Base remota con datos | Consulta de solo lectura el 8-DIC-2026 al esquema aislado de staging: 4 ranuras, 13 versiones aceptadas y 1 entrada de ranking. Son recuentos puntuales, no una demostración de producción. | Captura autorizada y redactada de la base y relación con una partida de prueba. |
| Solicitud y respuesta del servicio | `GET /v1/leaderboard?limit=10` de staging respondió HTTP 200 con una entrada y campos `items` y `next_cursor`. Un primer intento agotó 30 segundos; un reintento respondió. | Conservar una captura o salida redactada de solicitud y respuesta; demostrar también el envío de resultado final cuando exista. |
| Ranking cargado de la nube | El usuario observó una entrada real en el juego y la consulta pública devolvió una entrada. | Demostrar la pantalla final, el top 10 y el orden con datos de prueba suficientes. |
| Persistencia entre ejecuciones independientes | El usuario observó una subida tras reiniciar y cargó una restauración en staging. | Repetir y registrar el resultado con el paquete final y, para restore, otro Windows. |
| Error de conexión sin bloquear el juego | La partida pudo guardarse offline y sincronizarse después con sesión activa; existen pruebas headless. | Capturar el mensaje visible, probar inicio offline y reconexión con el paquete final sin poner en riesgo partidas reales. |

Para comprobar la respuesta pública sin imprimir alias ni identificadores, en
PowerShell se puede ejecutar:

```powershell
$r = Invoke-RestMethod -Uri 'https://dungeon-critters-staging.onrender.com/v1/leaderboard?limit=10' -TimeoutSec 60
"Entradas: $(@($r.items).Count); campos: $(($r.PSObject.Properties.Name | Sort-Object) -join ', ')"
```

El comando solo lee staging y puede fallar si el servicio está inactivo o la
red no responde; no demuestra la escritura ni la experiencia gráfica. Para
la evidencia visual usar cuentas y partidas de prueba, ocultar datos personales
y nunca mostrar cabeceras de autorización. No publicar volcados ni payloads.

## Uso durante el desarrollo con PSDK

Las funciones online se integran en los scripts del proyecto y se cargan al
abrirlo con Pokémon Studio/PSDK. No hace falta generar un APK ni un ejecutable
empaquetado para desarrollarlas.

Para activar las solicitudes remotas, el proceso de PSDK debe heredar estas
variables locales:

- `DUNGEON_CRITTERS_API_URL`: URL HTTPS de la API compatible.
- `DUNGEON_CRITTERS_CA_FILE`: ruta a un bundle CA PEM legible para validar TLS.
- `DUNGEON_CRITTERS_COMPATIBILITY_ID`: identidad configurada también en el
  servidor para la combinación de versiones del juego y PSDK.

No se incluyen valores privados ni tokens en el repositorio. La cuenta guarda
su sesión protegida con DPAPI de Windows. Sin la configuración, el juego sigue
en modo local y muestra que la autenticación o la nube no están disponibles.

La API opaca requiere aplicar la migración aditiva
`server/db/20261208_opaque_saves.sql` y activar explícitamente
`DUNGEON_CRITTERS_OPAQUE_SAVES_ENABLED=true` en un backend compatible. La
migración y el despliegue no forman parte de esta integración; el servidor
actual de staging no debe considerarse compatible hasta verificarlo.

## Bloqueos de integración con main

La rama `integration/cloud-release` parte de `main` y contiene el código
fuente de la integración. Tener los scripts en el proyecto no demuestra por
sí solo que el servicio remoto esté desplegado ni configurado.

- **Cuentas incompatibles:** la integración experimental reutiliza las
  sesiones y perfiles de `main` y añade el estado explícito de verificación.
  Si el servidor anterior no informa ese estado, el cliente mantiene la nube
  bloqueada. Un token protegido antiguo sin ese campo necesita renovarse o
  iniciar sesión otra vez. Falta validación real de extremo a extremo.
- **Tablas incompatibles:** ambos usan el nombre `save_versions`, pero `main`
  lo asocia a `cloud_slot_id` y un códec estructurado; el prototipo usa
  `slot`, bytes opacos y métricas de ranking. No se pueden aplicar ambas
  definiciones sobre la misma tabla. La migración experimental crea tablas
  `opaque_` separadas; una prueba PostgreSQL sintética conservó una versión
  estructurada. No convierte saves estructurados ni migra los datos opacos
  existentes de staging: aún falta diseñar y verificar su traslado.
- **TLS y permisos del servidor:** la integración reutiliza el helper
  PostgreSQL de `main`, que exige `verify-full` en producción. Las nuevas
  tablas habilitan RLS sin políticas públicas; una prueba local confirmó que
  un rol de lectura sin bypass no ve las versiones. El rol del backend y los
  permisos y políticas efectivos de Supabase requieren revisión en el entorno
  real antes de cualquier migración.
- **Configuración y despliegue:** el cliente requiere URL, CA e identidad
  compatibles con el servidor. El staging existente usa un backend anterior
  y no demuestra compatibilidad con las rutas opacas; faltan migración y
  despliegue autorizados. La reconexión tiene pruebas headless, pero no se ha
  comprobado en el PSDK conectado al backend nuevo.

Antes de ejecutar una migración o desplegar se necesitan respaldo y ensayo
aislado, inventario de datos de cada entorno y autorización específica. La
integración debe conservar los registros del prototipo en staging y los datos
existentes del backend anterior, sin presentar una transferencia como validada
antes de comprobarla.

## Acciones pendientes para la entrega

1. Acordar con el responsable y, si corresponde, el docente qué constituye
   una partida finalizada, la puntuación numérica, el nivel aplicable y cómo
   se relacionan con el ranking casual actual. Cambiar una decisión aprobada
   requiere autorización.
2. Implementar y probar el registro final y el top 10 con validaciones
   server-side e idempotencia, sin perder el guardado local.
3. Configurar y probar el flujo de desarrollo normal con PSDK contra un
   backend compatible. No se requiere generar un APK o ejecutable empaquetado.
   No habilitar restore de producto antes de sus gates de seguridad y
   validación.
4. Completar las cinco evidencias con datos de prueba reales y redactados,
   incluyendo dos ejecuciones independientes y un fallo de red.
