# frozen_string_literal: true

module RubyLspYard
  class Engine
    # Infers local variables and parameters from assignments and documentation.
    module Variables
      private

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
          types = documented_types(method, scope.self_type) { |doc| doc.param_types(name) }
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
