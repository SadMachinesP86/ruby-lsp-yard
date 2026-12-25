# frozen_string_literal: true

require "ruby_lsp/addon"

# Keep in sync with the Gemfile. The add-on patches internals, so new minor versions need checking first.
RubyLsp::Addon.depend_on_ruby_lsp!(">= 0.27.0.beta5", "< 0.28.0")

require_relative "../../ruby_lsp_yard"
require_relative "../../ruby_lsp_yard/inferrer_patch"

module RubyLspYard
  class Addon < ::RubyLsp::Addon
    # @param _global_state [RubyLsp::GlobalState]
    # @param _outgoing_queue [Thread::Queue]
    # @return [void]
    def activate(_global_state, _outgoing_queue)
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
