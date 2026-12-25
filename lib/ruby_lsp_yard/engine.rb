# frozen_string_literal: true

module RubyLspYard
  # Infers the types an expression may have, from YARD tags and local assignments.
  #
  # Works only on Prism nodes and a rubydex graph and knows nothing about ruby-lsp. Returns an empty array whenever it is
  # not sure. `nil` is left out of results: it is never the interesting receiver for navigation or completion.
  class Engine
    MAX_DEPTH = 50

    # Large literals are usually data, where the first few entries say enough
    MAX_LITERAL_ELEMENTS = 20

    # What is known about a method call apart from its receiver.
    #
    # @!attribute [r] name
    #   @return [Symbol]
    # @!attribute [r] arguments
    #   @return [Array<Prism::Node>]
    # @!attribute [r] block
    #   @return [Prism::BlockNode, Prism::BlockArgumentNode, nil]
    # @!attribute [r] scope
    #   @return [Scope]
    # @!attribute [r] depth
    #   @return [Integer]
    CallSite = Struct.new(:name, :arguments, :block, :scope, :depth)

    LITERALS = {
      Prism::StringNode => "String",
      Prism::InterpolatedStringNode => "String",
      Prism::XStringNode => "String",
      Prism::SymbolNode => "Symbol",
      Prism::InterpolatedSymbolNode => "Symbol",
      Prism::IntegerNode => "Integer",
      Prism::FloatNode => "Float",
      Prism::RationalNode => "Rational",
      Prism::ImaginaryNode => "Complex",
      Prism::RegularExpressionNode => "Regexp",
      Prism::InterpolatedRegularExpressionNode => "Regexp",
      Prism::LambdaNode => "Proc",
      Prism::TrueNode => "TrueClass",
      Prism::FalseNode => "FalseClass",
    }.freeze

    # Names with a meaning in YARD that are not classes
    SPECIAL_TYPES = { "Boolean" => %w[TrueClass FalseClass], "true" => ["TrueClass"], "false" => ["FalseClass"] }.freeze

    # @param graph [Rubydex::Graph]
    # @param doc_types [DocTypes]
    # @param rbs [RbsLibrary]
    def initialize(graph, doc_types: DocTypes.new, rbs: RbsLibrary.shared)
      @graph = graph
      @doc_types = doc_types
      @rbs = rbs
      @converter = RbsConverter.new(rbs) { |name| resolve_namespace(name, []) }
      @results = {}.compare_by_identity
    end

    # @param node [Prism::Node, nil]
    # @param scope [Scope]
    # @return [Array<Type>]
    def infer(node, scope)
      # Results only hold for one state of the graph
      @results.clear
      visit(node, scope, 0)
    end

    # @param name [String] type name, e.g. `Foo::Bar` or `Foo::Bar::<Bar>`
    # @return [Type, nil]
    def type_named(name)
      attached = name.sub(/::<[^>]+>\z/, "")
      declaration = resolve_namespace(attached, [])
      Type.new(declaration, singleton: attached != name) if declaration
    end

    private

    # Remembers each node's result: expressions often share parts, which would otherwise multiply the work
    def visit(node, scope, depth)
      return [] if node.nil? || depth > MAX_DEPTH
      return @results[node] if @results.key?(node)

      @results[node] = [] # in case the node turns out to depend on itself
      @results[node] = visit_node(node, scope, depth + 1)
    end

    def visit_node(node, scope, depth)
      literal = LITERALS[node.class]
      return named(literal) if literal

      case node
      when Prism::SelfNode
        [scope.self_type].compact
      when Prism::ArrayNode
        array_type(node, scope, depth)
      when Prism::HashNode
        hash_type(node, scope, depth)
      when Prism::RangeNode
        bounds = visit(node.left, scope, depth) | visit(node.right, scope, depth)
        named("Range").map { |type| Type.new(type.declaration, args: [bounds]) }
      when Prism::BeginNode
        visit(node.statements, scope, depth)
      when Prism::ParenthesesNode
        visit(node.body, scope, depth)
      when Prism::StatementsNode
        visit(node.body.last, scope, depth)
      when Prism::ElseNode
        visit(node.statements, scope, depth)
      when Prism::OrNode
        visit(node.left, scope, depth) | visit(node.right, scope, depth)
      when Prism::AndNode
        visit(node.right, scope, depth)
      when Prism::IfNode
        visit(node.statements, scope, depth) | visit(node.subsequent, scope, depth)
      when Prism::UnlessNode
        visit(node.statements, scope, depth) | visit(node.else_clause, scope, depth)
      when Prism::ConstantReadNode, Prism::ConstantPathNode
        declaration = resolve_namespace(node.slice, scope.nesting)
        declaration ? [Type.new(declaration, singleton: true)] : []
      when Prism::LocalVariableWriteNode
        visit(node.value, scope, depth)
      when Prism::LocalVariableReadNode
        infer_local(node.name, node.location.start_offset, scope_for(scope, node.depth), depth)
      when Prism::ItLocalVariableReadNode
        infer_block_parameter(scope.nodes.last, :it, scope, depth)
      when Prism::CallNode
        infer_call(node, scope, depth)
      else
        []
      end
    end

    def named(*names)
      names.filter_map { |name| type_named(name) }
    end

    # @return [Rubydex::Namespace, nil]
    def resolve_namespace(name, nesting)
      # rubydex does not understand a leading `::`
      nesting = [] if name.start_with?("::")
      declaration = @graph.resolve_constant(name.delete_prefix("::"), nesting)
      declaration = declaration.target if declaration.is_a?(Rubydex::ConstantAlias)
      declaration if declaration.is_a?(Rubydex::Namespace)
    end

    # Prism's `depth` counts how many scopes outward a variable was declared
    def scope_for(scope, levels)
      levels.zero? ? scope : Scope.new(scope.nesting, scope.self_type, scope.nodes[0...-levels] || [])
    end

    def array_type(node, scope, depth)
      elements = node.elements.first(MAX_LITERAL_ELEMENTS).map { |element| visit(element, scope, depth) }
      fixed = node.elements.size <= MAX_LITERAL_ELEMENTS && node.elements.none?(Prism::SplatNode)
      named("Array").map do |type|
        Type.new(type.declaration, args: [elements.flatten.uniq], elements: fixed ? elements : nil)
      end
    end

    def hash_type(node, scope, depth)
      pairs = node.elements.first(MAX_LITERAL_ELEMENTS).grep(Prism::AssocNode)
      args = [pairs.map(&:key), pairs.map(&:value)].map do |nodes|
        nodes.flat_map { |element| visit(element, scope, depth) }.uniq
      end
      named("Hash").map { |type| Type.new(type.declaration, args: args) }
    end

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
      return new_instance(receiver) if site.name == :new && receiver.singleton

      element = element_at(receiver, site)
      return element if element

      look_up(receiver, site) do |method, namespace|
        if method.is_a?(RBS::Definition::Method)
          rbs_return_types(method, namespace, receiver, site)
        else
          documented_types(method, receiver) { |comments| @doc_types.return_types(comments) }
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

    def new_instance(receiver)
      constructor = receiver.methods_named(:new).first
      if constructor.nil? || constructor.owner.name == "Class" || @rbs.definition(receiver.declaration)
        return [receiver.instance]
      end

      documented_types(constructor, receiver) { |comments| @doc_types.return_types(comments) } || []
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

    def documented_yield(method, receiver)
      method.definitions.each do |definition|
        params = @doc_types.yield_types(definition.comments.map(&:string))
        return params.map { |refs| resolve_refs(refs, nesting_of(method), receiver) } if params
      end

      nil
    end

    def infer_block_parameter(block, name, scope, depth)
      return [] unless block.is_a?(Prism::BlockNode) && depth <= MAX_DEPTH

      outer = scope_for(scope, 1)
      call = outer.nodes.last && call_with_block(outer.nodes.last, block)
      return [] unless call

      site = call_site(call, outer, depth)
      receivers(call, outer, depth).each do |receiver|
        types = BlockParameters.types_for(block, name, yielded_values(receiver, site)) do |elements|
          named("Array").map { |type| Type.new(type.declaration, args: [elements]) }
        end
        return types if types&.any?
      end

      []
    end

    # @return [Prism::CallNode, nil] nil for blocks given to `super`
    def call_with_block(node, block)
      while node
        return node if node.is_a?(Prism::CallNode) && node.block.equal?(block)

        node = node.compact_child_nodes.find { |child| covers?(child, block) }
      end
    end

    def enter(scope, block)
      Scope.new(scope.nesting, scope.self_type, scope.nodes + [block])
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

    # Only says no if both sides are known
    def accepts?(expected, actual)
      return true if expected.empty? || actual.empty?

      actual.any? do |type|
        expected.any? do |other|
          type.singleton == other.singleton && type.declaration.ancestors.any? { |a| a.name == other.declaration.name }
        end
      end
    end

    def infer_local(name, before, scope, depth)
      return [] if depth > MAX_DEPTH

      container = scope.nodes.last
      return [] unless container

      write = last_write(container, name, before)

      case write
      when nil
        case container
        when Prism::DefNode then infer_parameter(container, name, scope, depth + 1)
        when Prism::BlockNode then infer_block_parameter(container, name, scope, depth + 1)
        else []
        end
      when Prism::LocalVariableWriteNode, Prism::LocalVariableAndWriteNode
        visit(write.value, scope_at(write, scope), depth)
      when Prism::LocalVariableOrWriteNode
        infer_local(name, write.location.start_offset, scope, depth + 1) |
          visit(write.value, scope_at(write, scope), depth)
      else
        # Assigned in a way we can't follow, such as destructuring. Older assignments no longer apply.
        []
      end
    end

    # The write may be inside a block nested in `scope`, whose variables are numbered from that block
    def scope_at(write, scope)
      inner = []
      node = scope.nodes.last

      while node
        node = node.compact_child_nodes.find { |child| covers?(child, write) }
        inner << node if node.is_a?(Prism::BlockNode) || node.is_a?(Prism::LambdaNode)
      end

      Scope.new(scope.nesting, scope.self_type, scope.nodes + inner)
    end

    def covers?(outer, inner)
      outer.location.start_offset <= inner.location.start_offset && outer.location.end_offset >= inner.location.end_offset
    end

    # Finds the closest assignment above `before`. This follows source order only and does not consider branches.
    #
    # @return [Prism::Node, nil]
    def last_write(container, name, before)
      last = nil
      queue = container.compact_child_nodes.map { |child| [child, 0] }

      until queue.empty?
        node, level = queue.shift
        next if node.location.start_offset >= before

        case node
        when Prism::DefNode, Prism::ClassNode, Prism::ModuleNode, Prism::SingletonClassNode
          next
        when Prism::BlockNode, Prism::LambdaNode
          level += 1
        when Prism::LocalVariableWriteNode, Prism::LocalVariableOrWriteNode, Prism::LocalVariableAndWriteNode,
          Prism::LocalVariableOperatorWriteNode, Prism::LocalVariableTargetNode
          if node.name == name && node.depth == level && node.location.end_offset <= before &&
              (last.nil? || node.location.start_offset > last.location.start_offset)
            last = node
          end
        end

        queue.concat(node.compact_child_nodes.map { |child| [child, level] })
      end

      last
    end

    def infer_parameter(definition, name, scope, depth)
      parameters = definition.parameters
      return [] unless parameters
      return named("Array") if parameters.rest.is_a?(Prism::RestParameterNode) && parameters.rest.name == name
      return named("Hash") if parameters.keyword_rest.is_a?(Prism::KeywordRestParameterNode) &&
        parameters.keyword_rest.name == name
      return named("Proc") if parameters.block.is_a?(Prism::BlockParameterNode) && parameters.block.name == name

      types = documented_parameter(definition, name, scope)
      return types if types.any?

      default = (parameters.optionals + parameters.keywords).find do |parameter|
        parameter.respond_to?(:value) && parameter.name == name
      end
      default ? visit(default.value, scope, depth) : []
    end

    def documented_parameter(definition, name, scope)
      return [] unless scope.self_type

      scope.self_type.methods_named(definition.name).each do |method|
        types = documented_types(method, scope.self_type) { |comments| @doc_types.param_types(comments, name.to_s) }
        return types if types
      end

      []
    end

    # @param method [Rubydex::Declaration]
    # @param self_type [Type] what `self` means in the tag
    # @yieldparam comments [Array<String>]
    # @yieldreturn [Array<DocTypes::TypeRef>, nil]
    # @return [Array<Type>, nil] nil if no definition of the method has the tag
    def documented_types(method, self_type)
      method.definitions.each do |definition|
        refs = yield(definition.comments.map(&:string))
        return resolve_refs(refs, nesting_of(method), self_type) if refs
      end

      nil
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

      declaration = resolve_namespace(ref.name, nesting)
      return [] unless declaration

      # `Array<A, B>` is an array of either in YARD, not an Array with two type parameters
      args = [args.flatten.uniq] if args.size > 1 && @rbs.arity(declaration.name) == 1
      elements = ref.elements&.map { |refs| resolve_refs(refs, nesting, self_type) }
      [Type.new(declaration, args: args, elements: elements)]
    end
  end
end
