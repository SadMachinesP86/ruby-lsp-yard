# frozen_string_literal: true

require_relative "engine/calls"
require_relative "engine/variables"
require_relative "engine/documentation"

module RubyLspYard
  # Infers the types an expression may have, from YARD tags, assignments and core signatures.
  #
  # Works only on Prism nodes and a rubydex graph and knows nothing about ruby-lsp. Returns an empty array whenever it is
  # not sure. `nil` is left out of results: it is never the interesting receiver for navigation or completion.
  class Engine
    include Calls
    include Variables
    include Documentation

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
      @constants = ConstantLookup.new(graph)
      @doc_types = doc_types
      @rbs = rbs
      @converter = RbsConverter.new(rbs) { |name| @constants.find(name, []) }
      @assignments = Assignments.new
      @results = {}.compare_by_identity
      @variables = {}
    end

    # @param node [Prism::Node, nil]
    # @param scope [Scope]
    # @return [Array<Type>]
    def infer(node, scope)
      # Results only hold for one state of the graph
      @results.clear
      @variables.clear
      @program = scope.nodes.first
      visit(node, scope, 0)
    end

    # @param name [String] type name, e.g. `Foo::Bar` or `Foo::Bar::<Bar>`
    # @return [Type, nil]
    def type_named(name)
      attached = name.sub(/::<[^>]+>\z/, "")
      declaration = @constants.find(attached, [])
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
        infer_constant(node.slice, scope, depth)
      when Prism::LocalVariableReadNode
        infer_local(node.name, node.location.start_offset, scope_for(scope, node.depth), depth)
      when Prism::ItLocalVariableReadNode
        infer_block_parameter(scope.nodes.last, :it, scope, depth)
      when Prism::InstanceVariableReadNode, Prism::ClassVariableReadNode, Prism::GlobalVariableReadNode
        infer_variable(node.name, node.location.start_offset, scope, depth)
      when Prism::RequiredParameterNode, Prism::OptionalParameterNode, Prism::RestParameterNode,
        Prism::RequiredKeywordParameterNode, Prism::OptionalKeywordParameterNode, Prism::KeywordRestParameterNode,
        Prism::BlockParameterNode
        infer_local(node.name, node.location.start_offset, scope, depth)
      when Prism::CallNode
        infer_call(node, scope, depth)
      else
        Assignments::KINDS.key?(node.class) ? infer_assignment(node, scope, depth) : []
      end
    end

    # @return [Array<Type>] an Array with the given element types, or nothing if there is no Array class
    def array_of(types)
      named("Array").map { |type| Type.new(type.declaration, args: [types]) }
    end

    def named(*names)
      names.filter_map { |name| type_named(name) }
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
  end
end
