# Add the project's third type to the battle type display.
module UI
  class BattleType3Sprite < BattleType1Sprite
    private

    def data_source
      :type3
    end
  end
end

module DungeonCrittersBattleTypeSupport
  def create_type_sprite
    @type1_sprite = add_sprite(*type1_coordinates, NO_INITIAL_IMAGE, type: UI::BattleType1Sprite)
    @type2_sprite = add_sprite(*type2_coordinates, NO_INITIAL_IMAGE, type: UI::BattleType2Sprite)
    @type3_sprite = add_sprite(*type3_coordinates, NO_INITIAL_IMAGE, type: UI::BattleType3Sprite)
  end

  def type3_coordinates
    return -8, 2 if enemy?

    return 148, 10
  end

  def type3_triangle_coordinates
    type3_coordinates
  end
end

module BattleTypesThirdTypeLayout
  def create_sprites
    super
    reposition_type_sprites
  end

  def data=(pokemon)
    super
    reposition_type_sprites
  end

  private

  def reposition_type_sprites
    return unless @type1_sprite && @type2_sprite && @type3_sprite

    has_third_type = @type3_sprite.visible
    if has_third_type
      @type2_sprite.set_position(*type3_triangle_coordinates)
      @type3_sprite.set_position(*type3_coordinates)
    else
      @type2_sprite.set_position(*type2_coordinates)
    end
  end
end

if defined?(BattleUI::InfoBar)
  BattleUI::InfoBar.prepend(DungeonCrittersBattleTypeSupport)
  BattleUI::InfoBar.prepend(BattleTypesThirdTypeLayout)
end
