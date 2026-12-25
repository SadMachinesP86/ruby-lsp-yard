# frozen_string_literal: true

module RubyLspYard
  # Where an expression sits in its file.
  #
  # @!attribute [r] nesting
  #   @return [Array<String>] enclosing class and module names, outermost first
  # @!attribute [r] self_type
  #   @return [Type, nil]
  # @!attribute [r] nodes
  #   @return [Array<Prism::Node>] enclosing nodes that open a local variable scope, outermost first
  Scope = Struct.new(:nesting, :self_type, :nodes)
end
