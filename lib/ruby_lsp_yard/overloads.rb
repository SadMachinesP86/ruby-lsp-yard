# frozen_string_literal: true

module RubyLspYard
  # Picks which of a method's RBS overloads a call uses.
  module Overloads
    class << self
      # @param method_types [Array<RBS::MethodType>]
      # @param arguments [Array<Prism::Node>]
      # @param has_block [Boolean]
      # @yieldparam parameter [RBS::Types::t] type of a positional parameter
      # @yieldparam argument [Prism::Node]
      # @yieldreturn [Boolean, nil] whether the argument can be passed there, nil if that is unknown
      # @return [RBS::MethodType, nil] the closest one if none fits exactly, since code is often incomplete
      def pick(method_types, arguments, has_block, &compatible)
        candidates = method_types.select { |type| has_block ? type.block : !type.block&.required }
        fitting = candidates.select { |type| arity_fits?(type.type, arguments) }

        best_match(fitting) { |type| each_pair(type, arguments).map(&compatible) } || fitting.first || candidates.first
      end

      # @param method_type [RBS::MethodType]
      # @param arguments [Array<Prism::Node>]
      # @return [Array<Array(RBS::Types::t, Prism::Node)>] parameter types with the arguments passed for them
      def each_pair(method_type, arguments)
        function = method_type.type
        return [] unless function.is_a?(RBS::Types::Function)

        parameters = function.required_positionals + function.optional_positionals
        positional(arguments).take_while { |argument| !argument.is_a?(Prism::SplatNode) }
          .each_with_index.filter_map do |argument, index|
            parameter = parameters[index] || function.rest_positionals
            [parameter.type, argument] if parameter
          end
      end

      # @param candidates [Array<Object>]
      # @yieldparam candidate [Object]
      # @yieldreturn [Array<Boolean, nil>] whether each argument matches
      # @return [Object, nil] the first where every argument matches, or else the first where none is known not to
      def best_match(candidates)
        results = candidates.map { |candidate| [candidate, yield(candidate)] }
        match = results.find { |_, matches| matches.all? } || results.find { |_, matches| !matches.include?(false) }
        match&.first
      end

      private

      def arity_fits?(function, arguments)
        return true unless function.is_a?(RBS::Types::Function)
        return true if arguments.any?(Prism::SplatNode)

        required = function.required_positionals.size + function.trailing_positionals.size
        count = positional(arguments).size
        # Without keyword parameters, Ruby passes keywords as a trailing hash
        count += 1 if count < arguments.size && !keywords?(function)

        count >= required && (function.rest_positionals || count <= required + function.optional_positionals.size)
      end

      def keywords?(function)
        function.required_keywords.any? || function.optional_keywords.any? || function.rest_keywords
      end

      def positional(arguments)
        arguments.grep_v(Prism::KeywordHashNode)
      end
    end
  end
end
