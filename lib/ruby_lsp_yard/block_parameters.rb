# frozen_string_literal: true

module RubyLspYard
  # Works out which values end up in which block parameters, or in which variables of `a, b = value`.
  module BlockParameters
    class << self
      # @param block [Prism::BlockNode]
      # @param name [Symbol] parameter name, or `:it`
      # @param values [Array<Array<Type>>] the possible types of each value the block is called with
      # @return [Array<Type>, nil] nil if the type is unknown
      # @yieldparam types [Array<Type>]
      # @yieldreturn [Array<Type>] an array of the given types, for splat parameters
      def types_for(block, name, values, &array_of)
        parameters = block.parameters
        case parameters
        when Prism::BlockParametersNode
          assign(parameters.parameters, name, values, &array_of) if parameters.parameters
        when Prism::NumberedParametersNode
          values = spread(values) if parameters.maximum > 1
          values[name.to_s.delete_prefix("_").to_i - 1]
        when Prism::ItParametersNode
          values.first
        end
      end

      # @param target [Prism::MultiWriteNode, Prism::MultiTargetNode]
      # @param name [Symbol] variable name
      # @param types [Array<Type>] the possible types of the assigned value
      # @return [Array<Type>, nil] nil if the variable isn't among the targets
      # @yieldparam types [Array<Type>]
      # @yieldreturn [Array<Type>] an array of the given types, for splats
      def destructure(target, name, types, &array_of)
        rest = target.rest.is_a?(Prism::SplatNode) ? target.rest.expression : target.rest
        count = target.lefts.size + target.rights.size + (rest ? 1 : 0)
        find(target.lefts, rest, target.rights, name, unpack(types, count), &array_of)
      end

      private

      def assign(parameters, name, values, &array_of)
        # Like Ruby, unpack a lone array if there is more than one parameter to fill
        values = spread(values) if several?(parameters)
        front = parameters.requireds + parameters.optionals
        find(front, parameters.rest, parameters.posts, name, values, &array_of)
      end

      def several?(parameters)
        count = parameters.requireds.size + parameters.optionals.size + parameters.posts.size
        # A trailing comma, as in `|a,|`, counts too and is represented as a rest parameter
        count > 1 || (count == 1 && !parameters.rest.nil?)
      end

      def find(front, rest, back, name, values, &array_of)
        front.each_with_index do |parameter, index|
          found = match(parameter, name, values[index] || [], &array_of)
          return found if found
        end

        if rest.respond_to?(:name) && rest.name == name
          return array_of.call((values[front.size...values.size - back.size] || []).flatten.uniq)
        end

        # With fewer values than parameters, the last ones are still filled right after the first ones
        offset = [values.size - back.size, front.size].max
        back.each_with_index do |parameter, index|
          found = match(parameter, name, values[offset + index] || [], &array_of)
          return found if found
        end

        nil
      end

      def match(parameter, name, types, &array_of)
        if parameter.is_a?(Prism::MultiTargetNode)
          destructure(parameter, name, types, &array_of)
        elsif parameter.respond_to?(:name) && parameter.name == name
          types
        end
      end

      def spread(values)
        return values unless values.size == 1

        array?(values.first) ? unpack(values.first, 10) : values
      end

      # @return [Array<Array<Type>>] types by position; arrays of unknown length are treated as having `count` elements
      def unpack(types, count)
        return [types] unless array?(types)

        positions = types.map { |type| type.elements || Array.new(count) { type.args.first || [] } }
        Array.new(positions.map(&:size).max) { |index| positions.flat_map { |list| list[index] || [] }.uniq }
      end

      def array?(types)
        types.any? && types.all? { |type| type.name == "Array" }
      end
    end
  end
end
