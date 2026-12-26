# frozen_string_literal: true

require "ruby_lsp/addon"

# Keep in sync with the Gemfile. The add-on patches internals, so new minor versions need checking first.
RubyLsp::Addon.depend_on_ruby_lsp!(">= 0.27.0.beta5", "< 0.28.0")

require_relative "../../ruby_lsp_yard"
require_relative "../../ruby_lsp_yard/inferrer_patch"
require_relative "../../ruby_lsp_yard/hover"

module RubyLspYard
  class Addon < ::RubyLsp::Addon
    # @param global_state [RubyLsp::GlobalState]
    # @param _outgoing_queue [Thread::Queue]
    # @return [void]
    def activate(global_state, _outgoing_queue)
      @global_state = global_state
      DocTypes.redirect_yard_logger
      ::RubyLsp::TypeInferrer.prepend(InferrerPatch)
      InferrerPatch.enabled = true
      # Keeps the first completion from having to wait
      Thread.new { RbsLibrary.shared.load }
    end

    # @return [void]
    def deactivate
      InferrerPatch.enabled = false
    end

    # @param response_builder [RubyLsp::ResponseBuilders::Hover]
    # @param node_context [RubyLsp::NodeContext]
    # @param dispatcher [Prism::Dispatcher]
    # @return [void]
    def create_hover_listener(response_builder, node_context, dispatcher)
      Hover.new(response_builder, @global_state.type_inferrer, node_context, dispatcher)
    end

    # @return [String]
    def name
      "Ruby LSP YARD"
    end

    # @return [String]
    def version
      VERSION
    end
  end
end
