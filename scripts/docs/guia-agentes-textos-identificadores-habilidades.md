# Guia para agentes: textos, identificadores y habilidades

Consultar antes de crear o modificar habilidades, sus mensajes, tipos, registros
de Studio o integraciones con habilidades multiples en Dungeon Critters.
Este documento describe el codigo inspeccionado; las recomendaciones no implican
que todos los casos esten implementados o probados en el juego completo.

## Procedimiento de trabajo

1. Identificar el simbolo de datos, la clase registrada, el hook y sus llamadores.
   Criterio: poder explicar quien activa el efecto, quien lo recibe y cuando.
2. Verificar por separado los datos de Studio, los textos localizados y el registro
   Ruby. Criterio: cada identificador resuelve al dato esperado, sin fallback.
3. Revisar variantes de mensajes, alcance, acumulacion y estado por habilidad.
   Criterio: una prueba distingue el efecto correcto de una activacion duplicada,
   una habilidad suprimida o un mensaje atribuido a otro Critter.
4. Implementar en scripts personalizados, conservando firmas y contratos del
   motor. Criterio: el cambio no requiere editar archivos administrados por PSDK.
5. Ejecutar pruebas enfocadas y separar sus resultados de la comprobacion visual.
   Criterio: informar exactamente que se verifico y que requiere probar en juego.

## Fuentes y orden de carga

- [Habilidades propias](../00002%20Abilities/00000%20Type%20Predicates.rb):
  predicados de tipos, clases de habilidades y modificaciones de movimientos.
- [Nucleo multiple](../99999%20Multiple%20Abilities/00001%20Core.rb): resolver,
  contexto, instancias de efectos, clones y popups.
- [Eventos](../99999%20Multiple%20Abilities/00002%20Events.rb) y
  [compatibilidad](../99999%20Multiple%20Abilities/00003%20Compatibility.rb):
  rutas especiales que no se resuelven solo cambiando la pertenencia a una lista.
- [Resumen](../99999%20Multiple%20Abilities/00004%20Summary.rb) y
  [configuracion](../99999%20Multiple%20Abilities/README.md).
- [Guia de scripts personalizados](../HOW_TO_CREATE_A_CUSTOM_SCRIPT.md).

Los scripts personalizados se cargan despues de PSDK. Los prefijos numericos
ordenan la carga: las habilidades propias se definen antes del parche multiple.
Mantener carpetas y scripts con el formato de cinco digitos exigido por PSDK.
Los archivos de `psdk_scripts` son referencias de lectura: una actualizacion
puede reemplazarlos. Colocar las extensiones en scripts personalizados.
Persistir un parche no garantiza compatibilidad con futuras APIs del motor.

## Identificadores: contratos distintos

| Elemento | Ejemplo | Uso |
| --- | --- | --- |
| Simbolo Ruby | `:guiding_glow` | Registro, pertenencia y resolucion de datos |
| `dbSymbol` de Studio | `"guiding_glow"` | Identidad serializada que debe corresponder al simbolo |
| ID numerico | `235` | Referencia interna a la habilidad de Studio |
| `textId` / `text_id` | `235` en el ejemplo actual | Fila de nombre y descripcion |
| Clase de efecto | `Battle::Effects::Ability::GuidingGlow` | Implementacion Ruby del comportamiento |
| `klass` de los datos | `"Ability"` | Tipo de registro Studio; no es la clase Ruby concreta |
| ID de mensaje | `1260` en Guiding Glow | Texto de activacion; independiente del ID de habilidad |
| Nombre visible | Traduccion de `data_ability(symbol).name` | Presentacion, nunca identidad de la mecanica |

Aunque `id` y `textId` coincidan actualmente, no intercambiarlos. Un nombre
traducido, un nombre de clase y un simbolo no son equivalentes. Ruby diferencia
`"guiding_glow"` de `:guiding_glow`; respetar el tipo esperado por cada API.

[data_ability](../psdk_scripts/3_Studio.rb#L6) acepta IDs enteros o simbolos.
Para simbolos inexistentes puede devolver el registro `:__undef__`, no `nil`.
Una comprobacion con `&.` no detecta ese fallback. Validar explicitamente:

```ruby
symbol = :guiding_glow
entry = data_ability(symbol)
raise "Habilidad desconocida: #{symbol}" unless entry && entry.db_symbol == symbol
```

Registrar `register(:guiding_glow, GuidingGlow)` selecciona el efecto Ruby; no crea
el registro de Studio, sus traducciones ni la asignacion a una especie.
Comprobar las cuatro capas. Conservar IDs existentes; reservar nuevos IDs y filas
antes de usarlos. Manipular JSON y CSV con parsers, no con sustituciones globales
ni contando lineas fisicas de CSV, que pueden contener campos multilinea.

### Alias y tipos

[Drainfang](../00002%20Abilities/00004%20Drainfang.rb) registra `:drain_fang` y
`:drainfang` para la misma clase. Esto no convierte ambos simbolos en una sola
identidad de datos. El resolver elimina duplicados por simbolo, no por clase:
si existen ambos registros y aparecen juntos, pueden producir dos efectos y dos
curaciones. Elegir una identidad canonica; reservar el alias para compatibilidad.

[TypePredicates](../00002%20Abilities/00000%20Type%20Predicates.rb) define metodos
desde simbolos de datos y alias de presentacion. `type_light?` delega en
`type_luz?`; el tipo de datos sigue siendo `:luz`. Igualmente, `sound` corresponde
a `:music`, `honey` a `:thoney` y `vamp` a `:bat`. Un alias de metodo no registra
un tipo nuevo. La comprobacion `type_data.db_symbol == symbol` evita aceptar el
tipo de fallback como si fuera el solicitado.

## Textos y localizacion

[Studio::Ability](../psdk_scripts/3_Studio.rb#L400) obtiene el nombre con
`text_get(4, text_id)` y la descripcion con `text_get(5, text_id)`; `descr` es un
alias de `description`. Los mensajes de activacion de las habilidades propias
usan otra tabla, normalmente `19`. `MESSAGE_ID` no selecciona su descripcion.

Los IDs de tabla usados por las APIs no deben confundirse con el nombre fisico
del CSV. Confirmar la correspondencia en los metadatos de texto de Studio y en
su cargador antes de editar archivos. Mantener filas, columnas de idiomas y
variables de control alineadas; respetar la codificacion de los textos existentes.

### Desplazamientos automaticos

[PFM::Text.parse_with_pokemon](../psdk_scripts/4_Systems_000_General_1_PFM.rb#L99)
usa la fila base para el jugador, suma `1` para un enemigo en combate salvaje y
suma `2` para un enemigo en combate de entrenador. Por tanto:

```ruby
parse_text_with_pokemon(19, MESSAGE_ID, pokemon)
```

requiere revisar `MESSAGE_ID`, `MESSAGE_ID + 1` y `MESSAGE_ID + 2`. Reservar el
grupo completo, aunque las tres variantes tengan el mismo texto. Un ID aislado
existente no demuestra que sus variantes sean correctas. Los parsers para dos
Pokemon tienen reglas diferentes: leer el metodo usado, no extrapolar el grupo.

Advertencia del codigo actual: Mushroom Power-Up usa la base `1259` y Guiding
Glow usa `1260`. Sus filas derivadas se solapan. Illuminate usa `1256`, tambien
con variantes automaticas. Estas constantes confirman llamadas, no una reserva
correcta de textos: auditar las filas y coordinar cualquier reasignacion de IDs.

### Variables, actor y receptor

Usar las constantes de [PFM::Text](../psdk_scripts/4_Systems_000_General_1_PFM.rb#L8)
para sustituciones, conservando exactamente los tokens `[VAR ...]`, incluidos
indices y ceros. `parse_text_with_pokemon` sustituye `PKNICK[0]` por el apodo del
Pokemon recibido; ese objeto tambien controla el desplazamiento de fila.
La sustitucion de todas las variables de habilidad no es automatica.

```ruby
effect = user.ability_effect(:guiding_glow)
message = parse_text_with_pokemon(
  19, MESSAGE_ID, recipient,
  PFM::Text::PKNICK[0] => recipient.given_name,
  PFM::Text::ABILITY[1] => data_ability(effect.db_symbol).name
)
```

El ejemplo supone que las filas correspondientes estan reservadas. Revisar los
tokens realmente presentes en cada traduccion antes de escoger los indices.
El parser sustituye variables adicionales antes de las sustituciones normales;
una variable no resuelta puede desaparecer al limpiar los codigos de control.
Comprobar el resultado renderizado, no solo que la llamada devuelva una cadena.

Separar quien posee la habilidad de quien recibe el efecto. Mushroom Power-Up
muestra el popup de `@target`, pero construye el mensaje con el candidato que
recibe la mejora. En Guiding Glow ambos coinciden al activarse, y despues se
mejora tambien a los aliados. No intercambiar esos objetos por conveniencia.

## Resolver, estado y contexto de habilidades multiples

Consultar `ability_db_symbols` o `ability_list` para la lista resuelta y
`battle_ability_db_symbols` para las habilidades activas en combate. Esta ultima
puede estar vacia por Safari o supresion. Las prioridades actuales son:

1. Reemplazo temporal del battler, cuando existe.
2. Override individual persistente `pokemon.abilities = [...]`.
3. Configuracion especifica de especie y forma, despues configuracion de especie.
4. Lista de habilidades de los datos actuales de Studio.

El resolver de Pokemon aplica exclusiones de especie, elimina `:__undef__` y
duplicados y conserva el orden. Las listas temporales del battler tienen su
propia normalizacion. Por defecto se incluyen todos los slots distintos,
incluido el oculto; no se elige un unico slot aleatorio para el conjunto activo.
`pokemon.abilities = nil` restaura los valores por defecto; `[]` expresa una lista
vacia. Ruby considera verdaderos `[]` y `0`: no sustituir las pruebas de presencia
por interpretaciones de otros lenguajes.

Para pertenencia usar `has_ability?(:symbol)`, no igualdad con un unico
`ability_db_symbol`. En battlers, una coincidencia guarda `last_checked_ability`:
consultar pertenencia puede cambiar el efecto elegido por `ability_effect` sin
argumentos. Obtener siempre `ability_effect(:symbol)` para estado especifico y
conservar esa instancia mientras se realizan otras consultas.

`with_ability_context` y `with_popup_ability` restauran el contexto anterior con
`ensure`. Los hooks publicos preparados por el nucleo se ejecutan con el simbolo
del efecto. No convertir ese contexto temporal en cambios de habilidad guardados.
Los helpers privados no se envuelven automaticamente por `prepare_effect`.

Las instancias se cachean por battler y simbolo. Guardar contadores y banderas en
esa instancia, no en variables globales o de clase. El reset limpia caches y
reemplazos; supresion no equivale a borrar permanentemente las habilidades.
La copia de listas y efectos para la IA evita compartir estado mutable habitual,
pero `copy_state` copia contenedores Array/Hash, no cualquier objeto arbitrario:
verificar nuevos tipos de estado y referencias anidadas a battlers en simulacion.

## Hooks, alcance y acumulacion

| Caso actual | Contrato que debe preservarse |
| --- | --- |
| Guiding Glow / Illuminate | Entrada: `with == @target`; `who == with` tambien ocurre al iniciar combate |
| Hanging Rest | Salida: `who == @target` y `who != with`; omitir muertos y HP completo |
| Drainfang | El portador es `launcher`, no el defensor `target`; comprobar `skill.bite?`, dano, HP y Heal Block |
| Mushroom Power-Up | Fin de turno: portador vivo y presente; contador propio y `logic.generic_rng` |
| Echolocation | Override de `Battle::Move`, no un hook en su clase de Ability; conservar ambos caminos de precision |

En hooks de dano, distinguir ataques, dano indirecto y ausencia de movimiento.
`alias on_post_damage_death on_post_damage` en Drainfang cubre el defensor
debilitado; un cambio posterior del metodo no actualiza automaticamente el alias.
Verificar tambien golpes multiples, segundo golpe de Parental Bond y Dancer.

Respetar el retorno de cada hook: un multiplicador inactivo devuelve `1`; una
notificacion puede devolver `nil`; una prevencion sigue el contrato del motor.
El iterador se detiene ante un retorno Symbol. Un simbolo de depuracion devuelto
por accidente puede cancelar el procesamiento de las habilidades siguientes.

`@affect_allies = true` permite enumerar el efecto al procesar aliados, no filtra
por si mismo sus condiciones ni garantiza una unica aplicacion global.
Illuminate consulta `any_field_ability_active?(:illuminate)` y devuelve `0.75`
para ciertos tipos sin restringir el propietario. Con varios efectos elegibles,
el iterador puede multiplicar `0.75` varias veces. Decidir expresamente entre
acumulacion por portador y una sola aura de campo, y probar ambos escenarios.

Usar handlers para cambios de stats, curacion y otras operaciones que dependan de
prevenciones, historiales y animaciones. Hanging Rest modifica HP directamente:
es el comportamiento actual, no una plantilla universal de curacion. Revisar
tope de HP, efectos que bloquean curacion y actualizacion visual antes de copiarlo.

## Popups y resumen

`show_ability(holder)` debe identificar al propietario y la habilidad que activa
el efecto. El popup no es la lista completa; el resumen si debe leer el resolver.
El parche integra [SummaryRevamp](../00000%20Plugins/00003%20DMC_SummaryRevamp/00000%20SummaryRevamp.rb),
que muestra tres nombres a la vez y la descripcion seleccionada. Sus lineas de
descripcion usan un limite aproximado por caracteres, no medicion de pixeles:
comprobar textos largos, palabras sin espacios y todas las traducciones.

El parche espera a que termine el popup anterior, cierra barras retenidas y limpia
la animacion `:in_out` cacheada antes del siguiente popup. Mantener el bloqueo
visual y `scene_update_proc` durante la espera. Para llamadas fuera del hook:

```ruby
holder.with_ability_context(:guiding_glow) do
  scene.visual.show_ability(holder)
end
```

No lanzar popups paralelos independientes para la misma barra. Si se usa
`show_ability(holder, true)`, respetar su cierre con `hide_ability`. En simulacion
de IA las visuales son mocks: aceptar las firmas usadas por habilidades reales,
sin esperas ni dependencias de ventanas graficas.

## Ruby y mantenimiento del parche

- Reabrir la clase existente con su namespace exacto o usar un modulo con
  `prepend`; `include` no sustituye metodos ya definidos directamente en la clase.
- Leer `ancestors` y `method(...).owner` si hay varios parches. El ultimo modulo
  prepended tiene prioridad; `super` sigue esa cadena, no necesariamente PSDK.
- Preservar argumentos posicionales, keywords y bloques. En metodos definidos con
  `define_method`, reenviarlos explicitamente; Ruby 3 distingue keywords de Hash.
- Conservar visibilidad de helpers y evitar instalar wrappers duplicados. Un
  `defined?` comprueba existencia, no compatibilidad de firma o contrato.
- `dup` y `clone` son copias superficiales por defecto. Revisar caches y estado
  mutable al clonar battlers para IA. Evitar logica o textos dependientes del
  estado del combate real cuando se esta evaluando una simulacion.
- Mantener simbolos y tokens estables en traducciones. Escribir textos visibles
  en la fuente localizada correspondiente, no incrustarlos en comparaciones Ruby.

## Verificacion y cierre

Ejecutar desde `scripts`:

```powershell
ruby operations/tests/multiple_abilities_test.rb
```

[La suite](../operations/tests/multiple_abilities_test.rb) carga metodos concretos
de PSDK con fixtures sin interfaz. No carga automaticamente todas las habilidades
propias, todos los datos ni todas las traducciones. Ampliar pruebas para la
habilidad modificada y declarar sus limites, en lugar de extrapolar un resultado.

Antes de cerrar una tarea, comprobar:

- Registro Studio, simbolo Ruby, clase y textos resuelven sin fallback.
- Filas base y variantes no colisionan; los tokens se sustituyen en cada idioma.
- Portador, receptor y enemigo salvaje/de entrenador producen el mensaje correcto.
- Habilidades combinadas disparan efectos y popups una vez por evento previsto.
- Reset, supresion, salida, copia, transformacion y clones de IA preservan las reglas.
- Resumen, nombres largos y popups consecutivos se comprueban en el juego cuando
  la tarea depende de su apariencia; indicar si esa comprobacion no se realizo.

Para incidencias, separar evidencia de inferencia: una sintaxis valida no prueba
un efecto correcto, y un log `Interrupt` en el bucle de actualizacion no demuestra
por si solo un fallo en habilidades. Registrar la accion reproductora y el
callback concreto antes de atribuir la causa.