# frozen_string_literal: true

module RubyLspYard
  class Engine
    # Resolves types named in doc comments.
    module Documentation
      private

      # @param method [Rubydex::Declaration]
      # @param self_type [Type] what `self` means in the tag
      # @yieldparam doc [Doc]
      # @yieldreturn [Array<TypeRef>, nil]
      # @return [Array<Type>, nil] nil if no definition of the method has the tag
      def documented_types(method, self_type)
        method.definitions.each do |definition|
          refs = yield(doc_of(definition))
          return resolve_refs(refs, nesting_of(method), self_type) if refs
        end

        nil
      end

      def documented_yield(method, receiver)
        method.definitions.each do |definition|
          params = doc_of(definition).yield_types
          return params.map { |refs| resolve_refs(refs, nesting_of(method), receiver) } if params
        end

        nil
      end

      # @return [Doc]
      def doc_of(definition)
        @doc_types.read(definition.comments.map(&:string))
      end

      def nesting_of(method)
        method.owner.name.split("::").reject { |part| part.start_with?("<") }
      end

      def resolve_refs(refs, nesting, self_type)
        refs.flat_map { |ref| resolve_ref(ref, nesting, self_type) }.uniq
      end

      # @return [Array<Type>]
      def resolve_ref(ref, nesting, self_type)
        return [self_type] if ref.name == "self"
        return named(*SPECIAL_TYPES[ref.name]) if SPECIAL_TYPES.key?(ref.name)
        return [] unless ref.name.match?(/\A(::)?[A-Z]/)

        args = ref.params.map { |refs| resolve_refs(refs, nesting, self_type) }
        if %w[Class Module].include?(ref.name) && args.any?
          return args.flatten.map { |type| Type.new(type.declaration, singleton: true) }
        end

        declaration = @constants.find(ref.name, nesting)
        return [] unless declaration

        # `Array<A, B>` is an array of either in YARD, not an Array with two type parameters
        args = [args.flatten.uniq] if args.size > 1 && @rbs.arity(declaration.name) == 1
        elements = ref.elements&.map { |refs| resolve_refs(refs, nesting, self_type) }
        [Type.new(declaration, args: args, elements: elements)]
      end
    end
  end
end
