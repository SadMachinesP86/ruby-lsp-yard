# frozen_string_literal: true

module RubyLspYard
  # Shows the inferred type of the variable or parameter under the cursor.
  class Hover
    NODES = [
      *Assignments::KINDS.keys.reject { |node| node.name.start_with?("Prism::Constant") },
      Prism::LocalVariableReadNode, Prism::InstanceVariableReadNode, Prism::ClassVariableReadNode,
      Prism::GlobalVariableReadNode, Prism::ItLocalVariableReadNode,
      Prism::RequiredParameterNode, Prism::OptionalParameterNode, Prism::RestParameterNode,
      Prism::RequiredKeywordParameterNode, Prism::OptionalKeywordParameterNode, Prism::KeywordRestParameterNode,
      Prism::BlockParameterNode
    ].freeze

    EVENTS = NODES.map { |node| :"on_#{node.type}_enter" }.freeze

    # @param response_builder [RubyLsp::ResponseBuilders::Hover]
    # @param type_inferrer [RubyLsp::TypeInferrer] with {InferrerPatch} applied
    # @param node_context [RubyLsp::NodeContext]
    # @param dispatcher [Prism::Dispatcher]
    def initialize(response_builder, type_inferrer, node_context, dispatcher)
      @response_builder = response_builder
      @type_inferrer = type_inferrer
      @node_context = node_context
      dispatcher.register(self, *EVENTS)
    end

    EVENTS.each { |event| define_method(event) { |node| show(node) } }

    private

    def show(node)
      types = @type_inferrer.yard_types(node, @node_context)
      return if types.empty?

      name = node.respond_to?(:name) ? node.name : "it"
      @response_builder.push("```ruby\n#{name}: #{types.join(", ")}\n```", category: :title)
    end
  end
end
