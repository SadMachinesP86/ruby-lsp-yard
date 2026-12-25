# frozen_string_literal: true

module RubyLspYard
  class Engine
    # Infers what method calls return and pass to their blocks.
    module Calls
      private

      def infer_call(node, scope, depth)
        arguments = node.arguments&.arguments || []
        # `a.b = c` evaluates to `c`, whatever the method returns
        return visit(arguments.last, scope, depth) if node.attribute_write?

        site = call_site(node, scope, depth)
        receivers(node, scope, depth).flat_map { |receiver| return_types(receiver, site) }.uniq
      end

      def call_site(node, scope, depth)
        CallSite.new(node.name, node.arguments&.arguments || [], node.block, scope, depth)
      end

      def receivers(node, scope, depth)
        node.receiver ? visit(node.receiver, scope, depth) : [scope.self_type].compact
      end

      def return_types(receiver, site)
        return new_instance(receiver) if %i[new allocate].include?(site.name) && receiver.singleton

        element = element_at(receiver, site)
        return element if element

        look_up(receiver, site) do |method, namespace|
          if method.is_a?(RBS::Definition::Method)
            rbs_return_types(method, namespace, receiver, site)
          else
            documented_types(method, receiver, &:return_types) || attribute_types(method, receiver, site.depth)
          end
        end || []
      end

      # Goes through the implementations of a method, nearest first, until the block returns something. Overrides thereby
      # inherit documentation from their ancestors.
      #
      # @param receiver [Type]
      # @param site [CallSite]
      # @yieldparam method [Rubydex::Declaration, RBS::Definition::Method]
      # @yieldparam namespace [Rubydex::Namespace]
      # @return [Object, nil]
      def look_up(receiver, site)
        overridden = false

        receiver.lookup_chain.each do |namespace|
          declaration = namespace.member("#{site.name}()")
          result = yield(declaration, namespace) if declaration
          return result if result

          method = @rbs.definition(namespace)&.methods&.[](site.name)
          # An undocumented `User#select` or `#open` has nothing to do with the private methods in Kernel
          return if method&.private? && overridden

          result = yield(method, namespace) if method
          return result if result

          overridden ||= !declaration.nil?
        end

        nil
      end

      # An undocumented `attr_reader :foo` returns whatever `@foo` holds
      #
      # @return [Array<Type>, nil]
      def attribute_types(method, receiver, depth)
        return unless attribute?(method)

        types = variable_types(receiver, "@#{method.unqualified_name.delete_suffix("()")}", depth)
        types if types.any?
      end

      def attribute?(method)
        method.definitions.any? do |definition|
          definition.is_a?(Rubydex::AttrReaderDefinition) || definition.is_a?(Rubydex::AttrAccessorDefinition)
        end
      end

      def new_instance(receiver)
        # This makes a class, not an instance of Struct
        return [] if receiver.declaration.name == "Struct"

        constructor = receiver.methods_named(:new).first
        if constructor.nil? || constructor.owner.name == "Class" || @rbs.definition(receiver.declaration)
          return [receiver.instance]
        end

        documented_types(constructor, receiver, &:return_types) || []
      end

      # RBS can't describe which element of a tuple is returned
      def element_at(receiver, site)
        return unless receiver.elements

        argument = site.arguments.first
        case site.name
        when :[] then receiver.elements[argument.value] if site.arguments.one? && argument.is_a?(Prism::IntegerNode)
        when :first then receiver.elements.first unless argument
        when :last then receiver.elements.last unless argument
        end
      end

      def rbs_return_types(method, namespace, receiver, site)
        overload, bindings = match_overload(method, namespace, receiver, site)
        return [] unless overload

        result = overload.block&.type&.return_type
        if site.block && result&.free_variables&.any?
          values = block_values(overload, receiver, bindings)
          @converter.bind(result, block_result(site, values), bindings)
        end
        @converter.convert(overload.type.return_type, receiver, bindings)
      end

      # @return [Array<Type>] what the block given to a call evaluates to
      def block_result(site, values)
        block = site.block

        if block.is_a?(Prism::BlockNode)
          visit(block.body, enter(site.scope, block), site.depth)
        elsif block.is_a?(Prism::BlockArgumentNode) && block.expression.is_a?(Prism::SymbolNode)
          # `map(&:name)`
          call = CallSite.new(block.expression.unescaped.to_sym, [], nil, site.scope, site.depth)
          (values.first || []).flat_map { |type| return_types(type, call) }.uniq
        else
          []
        end
      end

      # @return [Array<Array<Type>>] the possible types of each value a method passes to its block
      def block_values(overload, receiver, bindings)
        function = overload.block&.type
        return [] unless function.is_a?(RBS::Types::Function)

        parameters = function.required_positionals + function.optional_positionals + function.trailing_positionals
        parameters.map { |parameter| @converter.convert(parameter.type, receiver, bindings) }
      end

      # @return [Array<Array<Type>>]
      def yielded_values(receiver, site)
        look_up(receiver, site) do |method, namespace|
          if method.is_a?(RBS::Definition::Method)
            overload, bindings = match_overload(method, namespace, receiver, site)
            overload&.block ? block_values(overload, receiver, bindings) : []
          else
            documented_yield(method, receiver)
          end
        end || []
      end

      # @return [Array(RBS::MethodType, Hash{Symbol => Array<Type>})] the overload with type variables known from the
      #   receiver and arguments
      def match_overload(method, namespace, receiver, site)
        bindings = class_bindings(namespace, receiver)
        overload = Overloads.pick(method.method_types, site.arguments, !site.block.nil?) do |parameter, argument|
          accepts?(@converter.convert(parameter, receiver, bindings), visit(argument, site.scope, site.depth))
        end
        return unless overload

        Overloads.each_pair(overload, site.arguments).each do |parameter, argument|
          next if parameter.free_variables.empty?

          @converter.bind(parameter, visit(argument, site.scope, site.depth), bindings)
        end
        [overload, bindings]
      end

      def class_bindings(namespace, receiver)
        return {} if receiver.singleton

        args = namespace.name == receiver.declaration.name ? receiver.args : []
        args = enumerable_args(receiver) if namespace.name == "Enumerable"
        @rbs.definition(namespace).type_params.zip(args).to_h { |name, types| [name, types || []] }
      end

      # A class that includes Enumerable has the elements its own `each` is documented to yield
      def enumerable_args(receiver)
        each = receiver.methods_named(:each).first
        values = each && documented_yield(each, receiver)
        values&.size == 1 ? values : receiver.args
      end

      # @return [Boolean, nil] nil if either side is unknown
      def accepts?(expected, actual)
        return if expected.empty? || actual.empty?

        actual.any? do |type|
          expected.any? do |other|
            type.singleton == other.singleton && type.declaration.ancestors.any? { |a| a.name == other.declaration.name }
          end
        end
      end
    end
  end
end
