module DMC
  module MultipleAbilities
    module SummaryAbilities
      def data=(pokemon)
        @data = pokemon
        @entries = pokemon.ability_db_symbols.map { |symbol| data_ability(symbol) }
        self.index = 0
      end
    end

    module SummaryStats
      private

      def init_ability
        add_text(13, 138, 294, 16, "#{text_get(33, 142)}: ")
        @ability_name = add_text(13, 154, 294, 16, :abilities_name, type: UI::SymMultilineText, color: 1)
      end
    end
  end
end

if defined?(UI::Summary_Abilities)
  UI::Summary_Abilities.prepend(DMC::MultipleAbilities::SummaryAbilities)
elsif defined?(UI::Summary_Stat)
  UI::Summary_Stat.prepend(DMC::MultipleAbilities::SummaryStats)
end