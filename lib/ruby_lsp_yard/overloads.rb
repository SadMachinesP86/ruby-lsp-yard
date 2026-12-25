# frozen_string_literal: true

module RubyLspYard
  # Picks which of a method's overloads a call uses.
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

      # @param docs [Array<Overload>]
      # @param arguments [Array<Prism::Node>]
      # @param has_block [Boolean]
      # @yieldparam overload [Overload]
      # @yieldparam name [Symbol] name of a positional parameter
      # @yieldparam argument [Prism::Node]
      # @yieldreturn [Boolean, nil]
      # @return [Overload, nil] unlike {pick}, nil if none fits, since the method may also have general documentation
      def pick_documented(docs, arguments, has_block, &compatible)
        fitting = docs.select { |doc| !doc.valid? || documented_arity_fits?(doc.parameters, arguments) }
        same_block = fitting.select { |doc| doc.block? == has_block }
        fitting = same_block if same_block.any?

        best_match(fitting) do |doc|
          names = [*doc.parameters&.requireds, *doc.parameters&.optionals].map { |node| node.name if node.respond_to?(:name) }
          pairs = names.zip(positional(arguments)).select(&:all?)
          pairs.map { |name, argument| compatible.call(doc, name, argument) }
        end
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

        count_fits?(
          arguments,
          required: function.required_positionals.size + function.trailing_positionals.size,
          optional: function.optional_positionals.size,
          rest: !function.rest_positionals.nil?,
          keywords: keywords?(function),
        )
      end

      # @param parameters [Prism::ParametersNode, nil]
      def documented_arity_fits?(parameters, arguments)
        # `(...)` takes anything
        return true if parameters&.keyword_rest.is_a?(Prism::ForwardingParameterNode)

        count_fits?(
          arguments,
          required: [*parameters&.requireds, *parameters&.posts].size,
          optional: [*parameters&.optionals].size,
          rest: !parameters&.rest.nil?,
          keywords: [*parameters&.keywords, *parameters&.keyword_rest].any?,
        )
      end

      def count_fits?(arguments, required:, optional:, rest:, keywords:)
        return true if arguments.any?(Prism::SplatNode)

        count = positional(arguments).size
        # Without keyword parameters, Ruby passes keywords as a trailing hash
        count += 1 if count < arguments.size && !keywords

        count >= required && (rest || count <= required + optional)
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
