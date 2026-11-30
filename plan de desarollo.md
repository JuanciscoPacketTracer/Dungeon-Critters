# Plan de desarrollo: partidas en la nube y ranking

Fecha de la auditoría: 30 de noviembre de 2026.

## Objetivos y criterio de éxito

1. **Guardar:** desde el juego, vincular una ranura local a un cloud slot y
   subir una partida completa, mostrando confirmación solo cuando la API la
   acepte. El juego y el guardado local siguen funcionando sin red.
2. **Cargar:** desde el juego, seleccionar una versión de la cuenta,
   descargarla, validarla y reconstruir una copia local recuperable, sin
   sobrescribir la partida actual. La activación productiva requiere la
   validación en un segundo dispositivo.
3. **Ranking:** consultar desde el juego una clasificación pública sin
   sesión, derivada de versiones aceptadas, que muestre los campos aprobados
   y destaque la fila propia cuando corresponda.

La fuente de requisitos es la [especificación #9](https://github.com/JuanciscoPacketTracer/dungeon-critters/issues/9),
sus incidencias y decisiones. El plan no modifica sus criterios ni autoriza
despliegues, migraciones, commits o cambios de arquitectura.

## Auditoría y punto de partida

| Ubicación | Evidencia | Interpretación |
| --- | --- | --- |
| Esta copia, rama `issue-23-sessions`, `a9a6657` | 495 archivos versionados modificados y 25 entradas sin seguimiento antes de crear este plan; sin cambios preparados. Hay cambios en datos del juego y guardados. | No actualizar, limpiar, fusionar ni sobrescribir este árbol sin preservar y revisar los cambios. |
| `origin/main`, `533e91a` | La rama actual está 18 commits detrás; el `main` local, 19. [#54](https://github.com/JuanciscoPacketTracer/dungeon-critters/pull/54) integró sesiones, perfil y subida; [#56](https://github.com/JuanciscoPacketTracer/dungeon-critters/pull/56) incorporó TLS de PostgreSQL. | Es una base versionada más reciente, no una demostración de los tres flujos desde el juego. La comparación usa la referencia local, comprobada contra GitHub durante la auditoría. |
| `Dungeon Critters-issue-32-23-integration` | Base `533e91a`, 10 archivos versionados modificados y 54 entradas sin seguimiento. Tiene cliente de subida, descarga/historial, códecs parciales y endpoint experimental de ranking. | Candidatos no integrados en `main`. Su [contrato](<../Dungeon Critters-issue-32-23-integration/docs/cloud-state-v1.md>) cubre entrenador, equipo, inventario, Bestiario y misiones, **no una partida completa**. |
| `Dungeon Critters-full-state-contracts` | Prototipos de mapa y suplemento; su [inventario](<../Dungeon Critters-full-state-contracts/docs/full-state-contracts.md>) enumera campos y subsistemas ausentes. | Evidencia útil para los códecs, no un candidato restaurable ni integración productiva. |
| `Dungeon Critters-issue-35-recovery` y `Dungeon Critters-issue-38-ranking` | Prototipos independientes de recuperación y ranking, con cambios sin seguimiento. | Comparar su procedencia y contratos con la copia de integración antes de seleccionar código. |
| `Dungeon Critters-menu-fix` | Correcciones experimentales de menú e introducción de texto, descritas en [validación offline](<../Dungeon Critters-menu-fix/docs/offline-menu-validation.md>) y [entrada de login](<../Dungeon Critters-menu-fix/docs/offline-login-input-validation.md>). | No es un worktree Git y sus archivos difieren de los de la copia de integración. La interfaz gráfica real sigue sin verificarse. |

El servidor sin seguimiento de esta copia es anterior al backend integrado:
su `PostgresStore` está declarado dentro de `InMemoryStore`, pero el arranque
busca `Server::PostgresStore`. La consulta SQL local también menciona una
columna de sesión que no coincide con su esquema. **No usar esta copia como
base del servidor sin resolverlo; preferir evaluar `origin/main`.**

### Hallazgos que bloquean la entrega

- **Formato incompleto:** faltan contratos y reconstrucción del mundo y
  subsistemas persistentes. No presentar el documento parcial como una
  copia completa. Incluye, entre otros, mapa, eventos, switches, variables,
  Crafting, dinero, PP y otros sistemas identificados en el inventario.
- **Restore cerrado:** en la copia de integración,
  `CloudRestoreSessionFactory.build` rechaza incondicionalmente el restore
  productivo; el flag del servidor no basta para habilitarlo. Conservar
  ambas protecciones hasta completar las puertas de seguridad y #43.
- **Subidas sucesivas:** el listener automático captura un `parent_version_id`
  fijo, que por defecto es `nil`. Tras aceptar la primera versión, una
  siguiente subida con ese mismo padre se registra como conflicto. Además,
  el cliente clasifica una respuesta `conflict` como operación exitosa y el
  runtime consume el snapshot cuando `success?` es verdadero. Corregir el
  seguimiento por ranura, la identidad de reintento y el tratamiento del
  conflicto antes de activar la subida automática.
- **Ranking experimental:** el servidor de integración deriva el ranking de
  versiones y perfiles al consultar; su cursor usa un offset sobre datos
  cambiantes y puede repetir u omitir filas. Debe demostrarse que el mejor
  resultado histórico sobrevive a la retención de versiones y que el coste
  de consulta es aceptable. La pantalla de esta copia solicita 20 filas pero
  representa 8 sin navegación visible; tampoco demuestra el resaltado propio.
- **Menús y entrada:** registrar una acción en un doble no demuestra que
  aparezca correctamente en el menú PSDK ni en el título. La copia
  `menu-fix` contiene una solución distinta que debe compararse e integrarse
  selectivamente, con pruebas del cargador real y del teclado.
- **Contratos duplicados:** las pruebas de integración cargaron códecs de
  cliente y servidor con constantes del mismo nombre y emitieron advertencias
  de redefinición. Las copias de esos archivos no son idénticas. Unificar o
  verificar explícitamente su paridad y orden de carga antes de integrarlos.
- **Infraestructura:** el despliegue actual, configuración, migraciones,
  correo y datos externos no se comprobaron en esta auditoría. La spec #9 y
  #16 mencionan Render, mientras existen cambios de empaquetado Heroku:
  no tratar eso como autorización para cambiar una decisión aprobada.

## Roadmap e hitos

Los hitos indican dependencias reales; los trabajos de exploración y pruebas
aisladas pueden avanzar en paralelo, pero una incidencia no debe declararse
completa mientras sus bloqueos y criterios oficiales sigan pendientes.

### Hito 0 — Base segura y selección de candidatos

**Primero.** Inventariar por archivo los cambios versionados y no versionados
de esta copia y de las copias candidatas; comparar contenido y procedencia
con `origin/main`. Identificar explícitamente cambios propios del juego,
guardados y certificados sin leer datos privados ni trasladarlos.

- Preparar una integración aislada basada en un commit identificado, sin
  modificar ni descartar ningún trabajo existente.
- Comparar las variantes de cliente, servidor, códecs y menú; no copiar
  directorios completos ni asumir que dos archivos con el mismo nombre son
  equivalentes.
- Registrar base, archivos seleccionados, dependencias, diferencias y pruebas.

**Salida:** inventario revisado y base de integración reproducible. Cualquier
operación destructiva, modificación de cambios ajenos, commit o push requiere
autorización.

### Hito 1 — Cuenta y transporte no bloqueante

**Base:** Hito 0; #21, #23, #24, #25, #26 y #33.

- Integrar el backend de cuenta y perfil más reciente y contrastar sus
  criterios con las incidencias, que aún están abiertas.
- Integrar login, renovación y cierre del cliente con HTTPS verificado y
  errores visibles; el juego local no debe depender de la red.
- Completar recuperación de acceso y la decisión/implementación de DPAPI
  exigida por #33. No guardar tokens en partidas ni en texto plano.
- Integrar entrada de cuenta en título y pausa (#39), con teclado, cancelación,
  cierre y ausencia de configuración probados con el cargador real.

**Salida:** ciclo de cuenta comprobado con datos sintéticos, pruebas de
aislamiento entre cuentas y validación gráfica Windows pendiente registrada.
Con #26 y #28 satisfechos, verificar primero la entrega inicial de #34
contra sus criterios oficiales: subida de una versión parcial desde un
guardado confirmado. Esta demostración no equivale al objetivo de partida
completa y desbloquea el trabajo de los códecs dependientes de #34.

### Hito 2 — Contrato de partida completa

**Base:** Hito 0 y entrega inicial de #34 verificada tras el Hito 1. Incidencias
#27–#32; no abrir pruebas a testers hasta completar los códecs requeridos.

- Integrar selectivamente entrenador/equipo, inventario, Bestiario y misiones;
  revisar identidad de objetos, versiones y catálogos reales.
- Completar switches, variables, self-switches, mapa/eventos y Crafting.
  Inventariar y resolver también los demás campos persistentes necesarios
  para una partida completa, incluido el estado de plugins instalado.
- Definir checkpoint seguro y compatibilidad exacta juego/PSDK/catálogos/plugins;
  validar JSON cerrado y límites. No deserializar `Marshal` recibido de la red.
- Probar exportación y reconstrucción con estado sintético, valores ausentes,
  `nil`, `false`, identidades compartidas, entradas incompatibles y fallos
  tardíos. No inventar defaults para campos desconocidos.

**Salida:** contrato completo y versionado, con pruebas de ida y vuelta y
evidencia de que ninguno de los subsistemas persistentes necesarios se pierde.
Los prototipos actuales no cumplen todavía esta puerta.

### Hito 3 — Guardado y sincronización desde el juego

**Base:** Hitos 1 y 2; ampliación de #34 para el contrato completo. La API
de `main` es una base parcial. La finalización de la pantalla #40 espera
también historial y conflictos del Hito 4.

- Capturar el documento estructurado de la misma instantánea confirmada
  localmente; vincular una ranura local a un único cloud slot de la cuenta.
- Mantener por ranura el padre confirmado y un `upload_id` estable por
  snapshot pendiente, también ante reintentos y reinicios según la spec.
  Una versión divergente debe conservarse como conflicto, no anunciarse como
  sincronizada ni descartar su estado pendiente sin gestión explícita.
- Preparar estados y reintentos limitados por ranura sin bloquear el juego;
  no anunciar sincronización sin evidencia del servidor. Completar la
  pantalla de estados y sus acciones tras implementar historial y conflictos.
- Probar primera y segunda subida, pérdida de respuesta, repetición idempotente,
  cambio de carga con el mismo ID, desconexión, conflictos y aislamiento.

**Salida:** guardado completo enviado desde el juego a una API de prueba,
confirmado y repetible; ninguna pérdida de la partida local.

### Hito 4 — Historial, restauración y conflictos

**Base:** Hitos 2 y 3; #35, #36, #37 y #41.

- Completar historial paginado, retención y descarga autenticada con hash,
  longitud, compatibilidad y aislamiento de cuenta/ranura.
- Preparar la reconstrucción en una copia aislada; publicar solo tras validar
  todo el grafo y proteger rollback ante fallos tardíos y efectos del runtime.
  Una restauración nunca sobrescribe silenciosamente la partida actual.
- Derivar el resumen en servidor y resolver los conflictos explícitamente;
  conservar ramas y no publicar ramas conflictivas en ranking.
- Completar la pantalla de estado de ranuras #40, con acciones de reintento
  válidas y los estados sincronizado, pendiente, conflicto y error.
- Mantener `remote_restore_enabled` desactivado por defecto y el bloqueo
  productivo del cliente mientras falte cobertura o validación.

**Salida:** restauración automatizada segura con datos sintéticos y pruebas
del runtime real pertinentes; aún no autoriza la activación productiva.

### Hito 5 — Ranking completo

**Base:** códec de Bestiario y resumen #32/#36, perfil #25, versiones y
conflictos #37; servidor #38 y pantalla #42. Se pueden probar prototipos en
paralelo, pero #38 y #42 conservan sus dependencias oficiales.

- Calcular en servidor medallas, especies capturadas y tiempo desde versiones
  aceptadas y validadas; reconciliar lista y contador del Bestiario según #36.
- Mantener por cuenta el mejor resultado histórico incluso si se poda el
  historial; excluir ramas conflictivas y datos privados.
- Implementar orden y desempates de #9, paginación consistente, límites y
  pruebas de rendimiento razonables para el volumen objetivo.
- Mostrar todas las filas accesibles, navegación, carga, vacío y errores;
  consulta pública sin sesión y resaltado propio solo tras identificar cuenta.

**Salida:** ranking público probado con cuentas sintéticas, incluidos empates,
resultados peores posteriores, conflictos, retención y privacidad.

### Hito 6 — Robustez, operación y validación final

**Base:** Hitos 1–5; #16, #43, #44 y #45.

- Ejecutar contratos HTTP, pruebas de PostgreSQL aislado, concurrencia,
  autorización, validación, TLS, reintentos, fallos parciales y redacción
  de secretos. Registrar lo ejecutado, omitido y sus límites.
- Completar entorno de prueba y recuperación operativa conforme a las
  decisiones aprobadas; migraciones y acciones contra servicios requieren
  autorización explícita y nunca credenciales en chat o repositorio.
- En Windows, comprobar interfaz, teclado, HTTPS con Ruby PSDK y DPAPI.
  En un segundo dispositivo, usar cuenta y partida de prueba controladas,
  verificar que la partida actual queda intacta y registrar el resultado.
- Ejecutar la validación final de #45, incluida la suite Ruby 3.0 indicada
  allí. Decidir y registrar la activación de restore **solo después** de #43;
  mantenerlo desactivado si alguna puerta falla.

**Salida:** evidencia de extremo a extremo para los tres objetivos y decisión
documentada. No declarar completo por pruebas headless o por un despliegue
parcial.

## Evidencia ejecutada y límites de esta auditoría

- En esta copia: `bundle exec ruby test\run.rb`, Ruby 3.4.4:
  **74 pruebas, 646 aserciones, 0 fallos, 0 errores y 0 omitidas**.
- En `Dungeon Critters-issue-32-23-integration`, cinco archivos ejecutados en
  procesos separados: integración de autenticación/subida/ranking, servidor
  de subida/ranking, ranking, runtime de subida y runtime de restore:
  **37 pruebas, 166 aserciones, 0 fallos, 0 errores y 0 omitidas**.
  Se usaron dobles y almacenamiento en memoria; hubo advertencias de
  constantes redefinidas. No se ejecutó la prueba PostgreSQL real.
- No se ejecutó el juego gráfico ni se accedió a partidas, credenciales o
  servicios de staging/producción. La CI PostgreSQL de #56 figura como
  aprobada en GitHub; no sustituye la validación de los prototipos locales.

## Próxima acción

Completar primero el Hito 0. Mensaje listo para un agente:

> Trabaja en modo solo lectura. Compara por archivo `origin/main` con los
> cambios de `Dungeon Critters-issue-32-23-integration`,
> `Dungeon Critters-full-state-contracts` y `Dungeon Critters-menu-fix`.
> Identifica dependencias, diferencias y candidatos de integración, incluidos
> archivos sin seguimiento y el tratamiento de conflictos de subida. No leas
> `Saves`, no contactes servicios, no copies ni modifiques archivos y no hagas
> commit o push. Devuelve un manifiesto con procedencia y orden de integración.
