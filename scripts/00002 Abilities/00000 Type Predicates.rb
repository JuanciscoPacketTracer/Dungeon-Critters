module DMC
  module TypePredicates
    TYPE_SYMBOLS = %i[
      normal fire water electric grass ice fighting poison ground flying psychic bug
      rock ghost dragon steel dark fairy luz music crystal fungi slime thoney bat
      skeleton goblin cosmic void magnetism worm reptile amphibian rodent bovine
      wolf arachnid guardian demon explosive holy dream yarn sweet fruit radiation
      chocolate hearth magic royal copper gold sulfur quartz amethyst magma salt diamond
    ].freeze
    DISPLAY_ALIASES = {
      air: :flying, earth: :ground, gemstone: :crystal, hooved: :bovine,
      honey: :thoney, light: :luz, mind: :psychic, plant: :grass,
      sound: :music, spirit: :ghost, sulfuric: :sulfur, vamp: :bat
    }.freeze

    TYPE_SYMBOLS.each do |symbol|
      define_method(:"type_#{symbol}?") do
        type_data = data_type(symbol)
        type_data.db_symbol == symbol && type?(type_data.id)
      end
    end

    DISPLAY_ALIASES.each do |name, symbol|
      alias_method :"type_#{name}?", :"type_#{symbol}?"
    end
  end
end

PFM::Pokemon.include(DMC::TypePredicates)
PFM::Skill.include(DMC::TypePredicates)
Battle::Move.include(DMC::TypePredicates)