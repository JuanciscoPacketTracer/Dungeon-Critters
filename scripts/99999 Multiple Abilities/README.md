# Multiple Abilities

These numbered custom scripts load after PSDK and the project's plugins. Do not
move them into `psdk_scripts`, or edit engine files to install this feature.

## Defaults and Configuration

Every creature uses all distinct abilities from its current Studio species/form
record, including the hidden slot. Duplicate slots do not stack. Existing saves
resolve their lists automatically; no save migration is required.

To configure a species, add entries to `SPECIES_ABILITIES` in `00001 Core.rb`:

```ruby
SPECIES_ABILITIES = {
  charizard: %i[blaze solar_power],
  [:charizard, 1] => %i[tough_claws]
}
```

Species exclusions can be defined in `EXCLUDED_ABILITIES`, using the same species
symbols. Both maps are empty by default. Individual persistent overrides can be
assigned in an event:

```ruby
pokemon.abilities = %i[intimidate rough_skin natural_cure]
pokemon.abilities = nil
```

The second assignment returns to species/form defaults. Temporary battle lists
use `battler.battle_abilities = [...]`; switching out clears those replacements.
Explicit individual overrides survive evolution; species/form defaults otherwise
follow the creature's current form.

## Battle Rules

- Each active ability has its own cached effect instance and state.
- The central iterator dispatches move, damage, status, accuracy, critical-hit,
  stat, weather, turn-end, and switch hooks. Modifiers stack in data order.
- Engine prevention/priority rules still short-circuit when a hook returns a
  stopping symbol. Multiple abilities do not bypass those rules.
- Ally-only abilities are dispatched separately without leaking unrelated ally
  effects. Special gas, commander, ruin, contact, and mega handlers use exact
  ability instances.
- Safari and suppression disable the battle list without discarding its state.
- Copy and swap effects transfer the full resolved pool. Fixed replacements,
  including Simple Beam, Worry Seed, Mummy, and Lingering Aroma, give one ability.
  Existing engine restrictions apply if any active ability forbids replacement.
- AI power and effectiveness calculations use the same list-aware battle paths.
  Mocked ability state is copied and rebound rather than shared with live battlers.
- The existing SummaryRevamp abilities page reads the resolved list: three names
  are visible together, with scrolling and the selected ability's description.
- Ability popups use the triggering ability's name. The next popup waits for the
  previous bar to leave; held bars are explicitly closed first.

Ability Capsule/Patch still change the legacy primary slot, not the full pool.
They do not grant another copy of an already active ability. The standard engine
AI's existing knowledge limits and heuristics are otherwise unchanged.

## Verification

From the `scripts` directory:

```powershell
ruby operations/tests/multiple_abilities_test.rb
```

The headless tests load selected current PSDK methods and check multi-ability
events, stacking, state isolation, suppression, copies, and popup sequencing.
Graphics, sound, the full game boot, and complete battles still require an
in-game check. Test a creature with Intimidate, Rough Skin, and Natural Cure:
enter battle, take a contact hit, switch out while statused, and inspect its
summary. Test two popup-producing abilities on entry and a held popup followed
by another activation. Also exercise doubles, mega evolution, Neutralizing Gas,
and an AI-controlled creature.

This is a monkey patch of PSDK 26.62 interfaces. Engine updates will not overwrite
these files, but future API changes can still require compatibility adjustments.