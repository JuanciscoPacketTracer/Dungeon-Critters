# frozen_string_literal: true

module DungeonCritters
  module Online
    module OnlineMenu
      ICON_ROWS = { open_leaderboard: 9, open_cloud_saves: 10, open_public_profile: 11 }.freeze
      ICON_FALLBACKS = { open_leaderboard: 0, open_cloud_saves: 5, open_public_profile: 3 }.freeze
      LABELS = {
        open_leaderboard: :menu_ranking, open_cloud_saves: :menu_cloud, open_public_profile: :menu_profile
      }.freeze

      module Buttons
        private

        def create_icon
          @icon = add_sprite(12, 0, 'menu_icons', 2, 1, type: SpriteSheet)
          @icon.nb_y = [@icon.bitmap.height / 22, 1].max
          @icon.select(0, icon_index)
          @icon.set_origin(@icon.width / 2, @icon.height / 2)
          @icon.set_position(@icon.x + @icon.ox, @icon.y + @icon.oy)
        end

        def icon_index
          action = GamePlay::Menu::ACTION_LIST[@index]
          row = ICON_ROWS.fetch(action) { return super }
          return row if row < @icon.nb_y

          ICON_FALLBACKS.fetch(action).clamp(0, @icon.nb_y - 1)
        end

        def text
          key = LABELS[GamePlay::Menu::ACTION_LIST[@index]]
          key ? DungeonCritters::Online::Text.get(key) : super
        end
      end

      module Scene
        def update_mouse(moved)
          @buttons.each_with_index do |button, index|
            next unless button.visible && button.simple_mouse_in?

            if moved
              if @index != index
                @index = index
                update_buttons
                play_cursor_se
              end
            elsif Mouse.trigger?(:LEFT)
              @index = index
              update_buttons
              play_decision_se
              action
            end
            return false
          end
          true
        end

        def visible=(value)
          super
          layout_online_menu_buttons if value && @buttons
        end

        private

        def create_buttons
          super
          layout_online_menu_buttons
        end

        def update_buttons
          super
          layout_online_menu_buttons
        end

        def layout_online_menu_buttons
          top = UI::PSDKMenuButtonBase::BASIC_COORDINATE.last
          spacing = UI::PSDKMenuButtonBase::OFFSET_COORDINATE.last
          count = [(Graphics.height - top) / spacing, 1].max
          @online_menu_scroll_offset ||= 0
          @online_menu_scroll_offset = @index if @index < @online_menu_scroll_offset
          @online_menu_scroll_offset = @index - count + 1 if @index >= @online_menu_scroll_offset + count
          @online_menu_scroll_offset = @online_menu_scroll_offset.clamp(0, [@buttons.length - count, 0].max)
          @buttons.each_with_index do |button, index|
            target_y = top + (index - @online_menu_scroll_offset) * spacing
            button.move(0, target_y - button.y)
            button.visible = index >= @online_menu_scroll_offset && index < @online_menu_scroll_offset + count
          end
        end
      end
    end
  end
end

if defined?(GamePlay::Menu) && defined?(UI::PSDKMenuButtonBase)
  UI::PSDKMenuButtonBase.prepend(DungeonCritters::Online::OnlineMenu::Buttons)
  GamePlay::Menu.prepend(DungeonCritters::Online::OnlineMenu::Scene)
end
