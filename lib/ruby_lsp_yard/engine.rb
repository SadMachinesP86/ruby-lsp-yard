# frozen_string_literal: true

module RubyLspYard
  # Infers the types an expression may have, from YARD tags and local assignments.
  #
  # Works only on Prism nodes and a rubydex graph and knows nothing about ruby-lsp. Returns an empty array whenever it is
  # not sure. `nil` is left out of results: it is never the interesting receiver for navigation or completion.
  class Engine
    MAX_DEPTH = 20

    LITERALS = {
      Prism::StringNode => "String",
      Prism::InterpolatedStringNode => "String",
      Prism::XStringNode => "String",
      Prism::SymbolNode => "Symbol",
      Prism::InterpolatedSymbolNode => "Symbol",
      Prism::ArrayNode => "Array",
      Prism::HashNode => "Hash",
      Prism::IntegerNode => "Integer",
      Prism::FloatNode => "Float",
      Prism::RationalNode => "Rational",
      Prism::ImaginaryNode => "Complex",
      Prism::RegularExpressionNode => "Regexp",
      Prism::InterpolatedRegularExpressionNode => "Regexp",
      Prism::RangeNode => "Range",
      Prism::LambdaNode => "Proc",
      Prism::TrueNode => "TrueClass",
      Prism::FalseNode => "FalseClass",
    }.freeze

    # Names with a meaning in YARD that are not classes
    SPECIAL_TYPES = { "Boolean" => %w[TrueClass FalseClass], "true" => ["TrueClass"], "false" => ["FalseClass"] }.freeze

    # @param graph [Rubydex::Graph]
    # @param doc_types [DocTypes]
    def initialize(graph, doc_types: DocTypes.new)
      @graph = graph
      @doc_types = doc_types
    end

    # @param node [Prism::Node, nil]
    # @param scope [Scope]
    # @return [Array<Type>]
    def infer(node, scope, depth = 0)
      return [] if node.nil? || depth > MAX_DEPTH

      depth += 1
      literal = LITERALS[node.class]
      return named(literal) if literal

      case node
      when Prism::SelfNode
        [scope.self_type].compact
      when Prism::ParenthesesNode
        infer(node.body, scope, depth)
      when Prism::StatementsNode
        infer(node.body.last, scope, depth)
      when Prism::ElseNode
        infer(node.statements, scope, depth)
      when Prism::OrNode
        infer(node.left, scope, depth) | infer(node.right, scope, depth)
      when Prism::AndNode
        infer(node.right, scope, depth)
      when Prism::IfNode
        infer(node.statements, scope, depth) | infer(node.subsequent, scope, depth)
      when Prism::UnlessNode
        infer(node.statements, scope, depth) | infer(node.else_clause, scope, depth)
      when Prism::ConstantReadNode, Prism::ConstantPathNode
        declaration = resolve_namespace(node.slice, scope.nesting)
        declaration ? [Type.new(declaration, true)] : []
      when Prism::LocalVariableWriteNode
        infer(node.value, scope, depth)
      when Prism::LocalVariableReadNode
        infer_local(node.name, node.location.start_offset, scope_for(scope, node.depth), depth)
      when Prism::CallNode
        infer_call(node, scope, depth)
      else
        []
      end
    end

    # @param name [String] type name, e.g. `Foo::Bar` or `Foo::Bar::<Bar>`
    # @return [Type, nil]
    def type_named(name)
      attached = name.sub(/::<[^>]+>\z/, "")
      declaration = resolve_namespace(attached, [])
      Type.new(declaration, attached != name) if declaration
    end

    private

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

    def infer_call(node, scope, depth)
      receivers = node.receiver ? infer(node.receiver, scope, depth) : [scope.self_type].compact
      receivers.flat_map { |receiver| return_types(receiver, node.name) }.uniq
    end

    def return_types(receiver, method_name)
      methods = receiver.methods_named(method_name)

      if method_name == :new && receiver.singleton && (methods.empty? || methods.first.owner.name == "Class")
        return [receiver.instance]
      end

      documented_types(methods, receiver) { |comments| @doc_types.return_types(comments) }
    end

    def infer_local(name, before, scope, depth)
      return [] if depth > MAX_DEPTH

      container = scope.nodes.last
      return [] unless container

      write = last_write(container, name, before)

      case write
      when nil
        container.is_a?(Prism::DefNode) ? infer_parameter(container, name, scope, depth + 1) : []
      when Prism::LocalVariableWriteNode, Prism::LocalVariableAndWriteNode
        infer(write.value, scope_at(write, scope), depth)
      when Prism::LocalVariableOrWriteNode
        infer_local(name, write.location.start_offset, scope, depth + 1) |
          infer(write.value, scope_at(write, scope), depth)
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
      default ? infer(default.value, scope, depth) : []
    end

    def documented_parameter(definition, name, scope)
      return [] unless scope.self_type

      methods = scope.self_type.methods_named(definition.name)
      documented_types(methods, scope.self_type) { |comments| @doc_types.param_types(comments, name.to_s) }
    end

    # Uses the nearest implementation that has the tag, so overrides inherit documentation from their ancestors.
    #
    # @param methods [Array<Rubydex::Declaration>]
    # @param self_type [Type] what `self` means in the tag
    # @yieldparam comments [Array<String>]
    # @yieldreturn [Array<DocTypes::TypeRef>, nil]
    # @return [Array<Type>]
    def documented_types(methods, self_type)
      methods.each do |method|
        method.definitions.each do |definition|
          refs = yield(definition.comments.map(&:string))
          next unless refs

          nesting = method.owner.name.split("::").reject { |part| part.start_with?("<") }
          return refs.flat_map { |ref| resolve_ref(ref, nesting, self_type) }.uniq
        end
      end

      []
    end

    # @return [Array<Type>]
    def resolve_ref(ref, nesting, self_type)
      return [self_type] if ref.name == "self"
      return named(*SPECIAL_TYPES[ref.name]) if SPECIAL_TYPES.key?(ref.name)
      return [] unless ref.name.match?(/\A(::)?[A-Z]/)

      if %w[Class Module].include?(ref.name) && ref.params.any?
        return ref.params.flat_map { |param| resolve_ref(param, nesting, self_type) }
            .map { |type| Type.new(type.declaration, true) }
      end

      declaration = resolve_namespace(ref.name, nesting)
      declaration ? [Type.new(declaration, false)] : []
    end
  end
end
