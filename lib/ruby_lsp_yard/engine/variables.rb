# frozen_string_literal: true

module RubyLspYard
  class Engine
    # Infers variables, constants and parameters from assignments and documentation.
    module Variables
      # Variables that are assigned more often than this rarely gain a new type from the rest
      MAX_ASSIGNMENTS = 10

      private

      def infer_local(name, before, scope, depth)
        return [] if depth > MAX_DEPTH

        container = scope.nodes.last
        return [] unless container

        write = last_write(container, before) do |node, level|
          node.respond_to?(:depth) && node.name == name && node.depth == level
        end
        return visit(write, scope_at(write, scope), depth) if write

        case container
        when Prism::DefNode then infer_parameter(container, name, scope, depth + 1)
        when Prism::BlockNode then infer_block_parameter(container, name, scope, depth + 1)
        else []
        end
      end

      # Infers an instance, class or global variable, preferring what was last assigned in the same method
      def infer_variable(name, before, scope, depth)
        return [] if depth > MAX_DEPTH

        index = scope.nodes.rindex { |node| !node.is_a?(Prism::BlockNode) && !node.is_a?(Prism::LambdaNode) }
        outer = Scope.new(scope.nesting, scope.self_type, scope.nodes[0..index])
        write = last_write(outer.nodes.last, before) { |node, _| node.name == name }
        types = write ? visit(write, scope_at(write, outer), depth) : []
        return types if types.any?

        case name
        when /\A\$/
          global = @constants.find_global(name.to_s)
          global ? declared_types([global], nil, depth) : []
        when /\A@@/
          owner = class_of(scope.nesting)
          owner ? variable_types(owner, name.to_s, depth) : []
        else
          scope.self_type ? variable_types(scope.self_type, name.to_s, depth) : []
        end
      end

      def infer_constant(name, scope, depth)
        declaration = @constants.find(name, scope.nesting)
        return [Type.new(declaration, singleton: true)] if declaration && !declaration.is_a?(Rubydex::Todo)

        constant = @constants.find_value(name, scope.nesting)
        types = constant ? declared_types([constant], nil, depth) : []
        return types if types.any?

        # rubydex can't tell what `Point = Struct.new(:x) { ... }` is, but only a class or module can have members
        declaration&.members&.any? ? [Type.new(declaration, singleton: true)] : []
      end

      # @param owner [Type] what `self` is where the variable is used
      # @param name [String] with the leading `@` or `@@`
      # @return [Array<Type>] what the variable holds according to its documentation or, failing that, all assignments
      def variable_types(owner, name, depth)
        declarations = owner.lookup_chain.filter_map { |namespace| namespace.member(name) }
        documented = declarations.lazy.filter_map { |declaration| documented_variable(declaration, owner) }.first
        documented || documented_attribute(owner, name) || declared_types(declarations, owner, depth)
      end

      def documented_attribute(owner, name)
        owner.methods_named(name.delete_prefix("@")).each do |method|
          types = attribute?(method) && documented_types(method, owner, &:return_types)
          return types if types && types.any?
        end

        nil
      end

      def documented_variable(declaration, owner)
        name = declaration.unqualified_name
        types = documented_types(declaration, owner) { |doc| doc.variable_types(name) || doc.return_types }
        types if types&.any?
      end

      # @param declarations [Array<Rubydex::Declaration>] variables or constants
      # @param owner [Type, nil] what `self` means in their documentation
      # @return [Array<Type>]
      def declared_types(declarations, owner, depth)
        types = declarations.flat_map do |declaration|
          # Assignments can depend on each other, or on themselves
          @variables[declaration.name] ||= begin
            @variables[declaration.name] = []
            documented_variable(declaration, owner) || core_value(declaration) || assigned_types(declaration, depth)
          end
        end

        without_vague(types.uniq)
      end

      # @return [Array<Type>, nil] the type of values like `ENV` and `$stdout`
      def core_value(declaration)
        type = @rbs.value_type(declaration.name)
        type && @converter.convert(type, nil, {})
      end

      def assigned_types(declaration, depth)
        declaration.definitions.first(MAX_ASSIGNMENTS).flat_map do |definition|
          found = @assignments.find(definition, declaration.unqualified_name, declaration.owner.name, @program)
          next [] unless found

          visit(found.node, Scope.new(found.nesting, self_in(found), found.nodes), depth)
        end
      end

      # `@list = []` says less than `@list = [User.new]`
      def without_vague(types)
        types.reject do |type|
          type.args.all?(&:empty?) && types.any? { |other| other.name == type.name && other.args.any?(&:any?) }
        end
      end

      def class_of(nesting)
        declaration = nesting.any? ? @constants.find(nesting.last, nesting[0...-1]) : @constants.find("Object", [])
        Type.new(declaration) if declaration
      end

      # @param assignment [Assignments::Assignment]
      # @return [Type, nil]
      def self_in(assignment)
        type = class_of(assignment.nesting)
        *outer, inner = assignment.nodes.reject { |node| node.is_a?(Prism::BlockNode) || node.is_a?(Prism::LambdaNode) }
        instance = case inner
        when Prism::DefNode then inner.receiver.nil? && !outer.last.is_a?(Prism::SingletonClassNode)
        when Prism::ProgramNode then true
        else false
        end
        type && !instance ? Type.new(type.declaration, singleton: true) : type
      end

      def infer_assignment(node, scope, depth)
        kind = Assignments::KINDS[node.class]
        declared = inline_type(node, scope, named_only: kind == :target)
        return declared if declared.any?

        case kind
        when :target
          infer_target(node, scope, depth)
        when :or
          previous_types(node, scope, depth) | visit(node.value, scope, depth)
        when :operator
          site = CallSite.new(node.binary_operator, [node.value], nil, scope, depth)
          previous_types(node, scope, depth).flat_map { |type| return_types(type, site) }.uniq
        else
          visit(node.value, scope, depth)
        end
      end

      # @return [Array<Type>] what a variable held before `node` changed it
      def previous_types(node, scope, depth)
        before = node.location.start_offset
        if node.respond_to?(:depth)
          infer_local(node.name, before, scope_for(scope, node.depth), depth + 1)
        elsif node.name.start_with?("@", "$")
          infer_variable(node.name, before, scope, depth + 1)
        else
          []
        end
      end

      # Reads `@type` in the comment directly above an assignment
      def inline_type(node, scope, named_only:)
        lines = node.source_lines
        last = node.location.start_line - 2
        first = last
        first -= 1 while first >= 0 && lines[first]&.match?(/\A\s*#/)
        comments = first < last ? lines[(first + 1)..last].map(&:strip) : []
        return [] unless comments.any? { |line| line.include?("@type") }

        refs = @doc_types.read(comments).variable_types(node.name, named_only: named_only)
        refs ? resolve_refs(refs, scope.nesting.flat_map { |part| part.split("::") }, scope.self_type) : []
      end

      # Infers a variable in `a, b = value` or `rescue Error => e`
      def infer_target(node, scope, depth)
        parent = scope.nodes.last
        parent = parent.compact_child_nodes.find { |child| covers?(child, node) } until parent.nil? || assigns?(parent, node)

        case parent
        when Prism::MultiWriteNode
          values = visit(parent.value, scope, depth)
          BlockParameters.destructure(parent, node.name, values) { |types| array_of(types) } || []
        when Prism::RescueNode
          return named("StandardError") if parent.exceptions.empty?

          parent.exceptions.flat_map { |error| visit(error, scope, depth) }.select(&:singleton).map(&:instance)
        else
          []
        end
      end

      def assigns?(parent, target)
        case parent
        when Prism::MultiWriteNode then !covers?(parent.value, target)
        when Prism::RescueNode then parent.reference.equal?(target)
        end
      end

      # Finds the closest assignment above `before`. This follows source order only and does not consider branches.
      #
      # @yieldparam node [Prism::Node] an assignment
      # @yieldparam level [Integer] how many blocks it is nested in
      # @yieldreturn [Boolean] whether it assigns the variable in question
      # @return [Prism::Node, nil]
      def last_write(container, before)
        last = nil
        queue = container.compact_child_nodes.map { |child| [child, 0, nil] }

        until queue.empty?
          node, level, finish = queue.shift
          next if node.location.start_offset >= before

          case node
          when Prism::DefNode, Prism::ClassNode, Prism::ModuleNode, Prism::SingletonClassNode
            next
          when Prism::BlockNode, Prism::LambdaNode
            level += 1
          when Prism::MultiWriteNode
            # In `a, b = b, a` the targets don't change until the whole statement is done
            finish = node.location.end_offset
          else
            if Assignments::KINDS.key?(node.class) && (finish || node.location.end_offset) <= before &&
                (last.nil? || node.location.start_offset > last.location.start_offset) && yield(node, level)
              last = node
            end
          end

          queue.concat(node.compact_child_nodes.map { |child| [child, level, finish] })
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
          types = documented_types(method, scope.self_type) do |doc|
            doc.param_types(name) || doc.overloads.filter_map { |overload| overload.param_types(name) }.reduce(:|)
          end
          return types if types
        end

        []
      end

      def infer_block_parameter(block, name, scope, depth)
        return [] unless block.is_a?(Prism::BlockNode) && depth <= MAX_DEPTH

        outer = scope_for(scope, 1)
        call = outer.nodes.last && call_with_block(outer.nodes.last, block)
        return [] unless call

        site = call_site(call, outer, depth)
        receivers(call, outer, depth).each do |receiver|
          types = BlockParameters.types_for(block, name, yielded_values(receiver, site)) { |types| array_of(types) }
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

      # Prism's `depth` counts how many scopes outward a variable was declared
      def scope_for(scope, levels)
        levels.zero? ? scope : Scope.new(scope.nesting, scope.self_type, scope.nodes[0...-levels] || [])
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

      def enter(scope, block)
        Scope.new(scope.nesting, scope.self_type, scope.nodes + [block])
      end

      def covers?(outer, inner)
        outer.location.start_offset <= inner.location.start_offset && outer.location.end_offset >= inner.location.end_offset
      end
    end
  end
end
