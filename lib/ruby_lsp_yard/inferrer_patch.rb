# frozen_string_literal: true

module RubyLspYard
  # Makes ruby-lsp ask {Engine} for receiver types before using its own heuristics.
  #
  # ruby-lsp has no API for this, so everything that depends on its internals is kept in this file:
  # `TypeInferrer#infer_receiver_type`, `#infer_self_type`, `@graph`, and `NodeContext`'s `@nesting_nodes`.
  module InferrerPatch
    class << self
      # @return [Boolean] a prepended module can't be removed, so deactivating the add-on turns it off instead
      attr_accessor :enabled
    end

    # @param node_context [RubyLsp::NodeContext]
    # @return [RubyLsp::TypeInferrer::Type, nil]
    def infer_receiver_type(node_context)
      return super unless InferrerPatch.enabled

      type, has_method = yard_receiver_type(node_context)
      return super unless type
      return type if has_method

      # The documented type may be too general, like Object. A guess that has the method is more useful then.
      guess = super
      guess && method?(guess.name, node_context.node.name) ? guess : type
    end

    private

    def method?(type_name, method_name)
      declaration = @graph[type_name]
      declaration.is_a?(Rubydex::Namespace) && !declaration.find_member("#{method_name}()").nil?
    end

    # @return [Array(RubyLsp::TypeInferrer::Type, Boolean), nil] the type and whether it has the method being called
    def yard_receiver_type(node_context)
      node = node_context.node
      return unless node.is_a?(Prism::CallNode) && node.receiver && !node.receiver.is_a?(Prism::SelfNode)

      @yard_engine ||= Engine.new(@graph)
      self_name = infer_self_type(node_context)&.name
      scope = Scope.new(
        node_context.nesting.reject { |part| part.start_with?("<") },
        self_name && @yard_engine.type_named(self_name),
        node_context.instance_variable_get(:@nesting_nodes),
      )

      # ruby-lsp only accepts one type. Prefer a union member that has the method being called.
      types = @yard_engine.infer(node.receiver, scope)
      match = types.find { |candidate| candidate.methods_named(node.name).any? }
      type = match || types.first
      [RubyLsp::TypeInferrer::Type.new(type.name), !match.nil?] if type
    rescue StandardError, ScriptError, SystemStackError => e
      # Never let a bug here break features that work without the add-on. ruby-lsp itself only rescues StandardError, so
      # anything else, such as a LoadError from a missing gem, would stop the server.
      warn("ruby-lsp-yard: #{e.full_message(highlight: false)}")
      nil
    end
  end
end
