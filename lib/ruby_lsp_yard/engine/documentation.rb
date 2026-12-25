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

      # @param site [CallSite]
      # @return [Array<Type>, nil]
      def documented_result(method, receiver, site)
        documented_types(method, receiver) do |doc|
          overload = overload_for(doc, method, receiver, site)
          overload&.return_types || doc.return_types || doc.overloads.filter_map(&:return_types).first
        end
      end

      # @param site [CallSite, nil] nil if any call will do
      # @return [Array<Array<Type>>, nil] the possible types of each value the method passes to its block
      def documented_yield(method, receiver, site = nil)
        method.definitions.each do |definition|
          doc = doc_of(definition)
          overload = overload_for(doc, method, receiver, site) if site
          params = overload&.yield_types || doc.yield_types || doc.overloads.filter_map(&:yield_types).first
          return params.map { |refs| resolve_refs(refs, nesting_of(method), receiver) } if params
        end

        nil
      end

      # @return [Overload, nil]
      def overload_for(doc, method, receiver, site)
        return if doc.overloads.empty?

        Overloads.pick_documented(doc.overloads, site.arguments, !site.block.nil?) do |overload, name, argument|
          expected = resolve_refs(overload.param_types(name) || [], nesting_of(method), receiver)
          accepts?(expected, visit(argument, site.scope, site.depth))
        end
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
