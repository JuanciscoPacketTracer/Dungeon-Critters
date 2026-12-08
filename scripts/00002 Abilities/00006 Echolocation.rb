module Battle
  module Effects
    class Ability
      class Echolocation < Ability
      end

      register(:echolocation, Echolocation)
    end
  end

  class Move
    module EcholocationAccuracy
      def bypass_accuracy?(user, targets)
        return true if user.has_ability?(:echolocation)

        super
      end

      def bypass_chance_of_hit?(user, target)
        return true if user.has_ability?(:echolocation)

        super
      end
    end

    prepend EcholocationAccuracy
  end
end