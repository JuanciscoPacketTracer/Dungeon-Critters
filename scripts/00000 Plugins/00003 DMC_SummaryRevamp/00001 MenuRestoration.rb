# Register project menu entries without replacing the PSDK menu scene.
module DungeonCrittersMenuRestoration
  module_function

  def quests
    return $quests if defined?($quests) && $quests
    return PFM.game_state.quests if defined?(PFM) && PFM.respond_to?(:game_state)

    nil
  end

  def quests_available?
    quest_manager = quests
    quest_manager && quest_manager.active_quests.any?
  end

  def latest_quest
    quest_manager = quests
    return unless quest_manager

    quest_manager.active_quests.values.last
  end
end

module UI
  class DungeonCrittersMenuButton < PSDKMenuButtonBase
    private

    def project_icon_index
      raise NotImplementedError
    end

    def icon_index
      project_icon_index
    end
  end

  class CraftingMenuButton < DungeonCrittersMenuButton
    def text
      'Crafting'
    end

    private

    def project_icon_index
      6
    end
  end

  class QuestMenuButton < DungeonCrittersMenuButton
    def text
      'Quests'
    end

    private

    def project_icon_index
      7
    end
  end
end

if defined?(GamePlay::Menu)
  GamePlay::Menu.register_button(:open_crafting) do
    GamePlay.respond_to?(:open_craft_system_ui) &&
      GamePlay.craft_system_class
  end
  GamePlay::Menu.register_button(:open_quests) do
    GamePlay.respond_to?(:open_quest_ui) &&
      DungeonCrittersMenuRestoration.quests_available?
  end
  GamePlay::Menu.register_button_overwrite(7) { UI::CraftingMenuButton }
  GamePlay::Menu.register_button_overwrite(8) { UI::QuestMenuButton }

  module GamePlay
    class Menu
      module DungeonCrittersQuestCard
        def create_graphics
          super
          create_current_quest_card
        end

        private

        def create_current_quest_card
          quest = DungeonCrittersMenuRestoration.quests&.active_quests&.values&.select do |candidate|
            data_quest(candidate.quest_id).is_primary
          end&.last || DungeonCrittersMenuRestoration.latest_quest
          return unless quest

          quest_data = data_quest(quest.quest_id)
          @current_quest_card = UI::SpriteStack.new(@viewport)
          @current_quest_card.add_sprite(0, 0, 'quest/win_menu')
          @current_quest_card.add_text(
            10,
            5,
            165,
            16,
            "QUEST : #{quest_data.name}",
            color: 0
          )
          objective = quest.objective_text_list.find { |entry| !entry[1] }
          objective_text = @current_quest_card.add_text(10, 26, 165, 16, '', color: 0)
          objective_text.multiline_text = objective ? objective[0] : ''
        end
      end

      prepend DungeonCrittersQuestCard

      private

      def open_crafting
        GamePlay.open_craft_system_ui
      end

      def open_quests
        GamePlay.open_quest_ui
      end
    end
  end
end

if defined?(UI::Quest::QuestList)
  module DungeonCrittersQuestOrder
    def initialize(viewport, quest_hash, category)
      super(viewport, quest_hash.to_a.reverse.to_h, category)
    end
  end

  UI::Quest::QuestList.prepend(DungeonCrittersQuestOrder)
end
