# Terrenos de batalla

Los terrenos de mapa se configuran en
[`00000 Battle Terrains.rb`](../scripts/99999%20Battle%20Terrains/00000%20Battle%20Terrains.rb),
en la constante `DMC::BattleTerrains::MAPS`. Por ejemplo:

```ruby
MAPS = {
  1 => :village_grounds,
  2 => :rocky_ground,
  15 => :graveyard
}.freeze
```

Los números son los ID de los mapas de RPG Maker, no los nombres de sus
archivos ni los terrain tags de las casillas. Añadir una línea por mapa. Los
mapas no incluidos no reciben un terreno especial. Los símbolos disponibles son:

| Símbolo | Terreno |
| --- | --- |
| `:village_grounds` | Terreno del Poblado |
| `:rocky_ground` | Terreno Pedregoso |
| `:haunted_grounds` | Terreno Embrujado |
| `:graveyard` | Cementerio |
| `:library` | Biblioteca |
| `:trial_grounds` | Campo de Pruebas |

Cada combate empieza con el terreno configurado para el mapa y sin límite de
turnos. Un movimiento o habilidad puede reemplazarlo durante ese combate; cuando
el reemplazo termina, el terreno del mapa no regresa hasta el siguiente combate.
La configuración es común a las partidas y no requiere modificar sus guardados.

Las bonificaciones ofensivas dependen del tipo efectivo del movimiento, no del
tipo de su usuario. No se acumulan: si un movimiento tiene varios tipos
afectados, una bonificación prevalece sobre una penalización. En el Terreno
Pedregoso, un Critter Flying también pierde velocidad si tiene Rock o Ground,
porque esas ventajas afectan movimientos y no sus atributos. En Cementerio,
Spirit/Bone reduce una sola vez el daño de los movimientos calculados contra
el Critter. En Campo de Pruebas se potencia ese daño, se impiden los críticos y
se omite la comprobación de precisión, pero se mantienen protecciones,
inmunidades y demás reglas de selección y prevención.
Los movimientos que dependen del entorno del mapa siguen usando ese entorno
cuando está activo uno de estos terrenos.

Los multiplicadores de daño usan la fórmula normal del motor después de la
eficacia de tipos. Los movimientos con fórmulas especiales de daño fijo que
omiten esa fórmula no reciben esos multiplicadores; el daño indirecto tampoco.
Los porcentajes propuestos para Cementerio y Campo de Pruebas requieren balance
en juego.

Los mensajes se mantienen en `Data/Text/Dialogs/190001.csv` y su copia de
`resources/Data/Text/Dialogs/190001.csv`, en el orden de los símbolos de la
tabla. Después de modificarlos, regenerar los `.dat` para inglés y español
mediante la compilación de textos de PSDK.

No se necesitan gráficos para la mecánica: se muestra un mensaje al entrar y
se conserva el fondo habitual de la batalla. Un fondo o animación específicos
por terreno serían una ampliación visual independiente.
