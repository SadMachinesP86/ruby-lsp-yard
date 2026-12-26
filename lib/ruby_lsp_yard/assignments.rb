# frozen_string_literal: true

module RubyLspYard
  # Finds the syntax tree of assignments that rubydex only knows the location of.
  class Assignments
    # @!attribute [r] node
    #   @return [Prism::Node]
    # @!attribute [r] nodes
    #   @return [Array<Prism::Node>] enclosing nodes that open a scope, outermost first
    # @!attribute [r] nesting
    #   @return [Array<String>] enclosing class and module names, outermost first
    Assignment = Struct.new(:node, :nodes, :nesting)

    # Every kind of assignment to a named variable or constant, by how it determines the new value
    KINDS = {
      "WriteNode" => :write,
      "OrWriteNode" => :or,
      "AndWriteNode" => :and,
      "OperatorWriteNode" => :operator,
      "TargetNode" => :target,
    }.flat_map do |suffix, kind|
      %w[LocalVariable InstanceVariable ClassVariable GlobalVariable Constant].map do |variable|
        [Prism.const_get("#{variable}#{suffix}"), kind]
      end
    end.to_h.freeze

    SCOPES = [
      Prism::ProgramNode, Prism::ClassNode, Prism::ModuleNode, Prism::SingletonClassNode, Prism::DefNode,
      Prism::BlockNode, Prism::LambdaNode,
    ].freeze

    MAX_CACHED_FILES = 50
    MAX_FILE_SIZE = 1_000_000

    def initialize
      @files = {}
      @current = [nil, nil]
    end

    # @param definition [Rubydex::Definition]
    # @param name [String]
    # @param owner [String] name of the class or module the variable belongs to
    # @param program [Prism::ProgramNode, nil] the file being edited, which may differ from what is on disk
    # @return [Assignment, nil]
    def find(definition, name, owner, program)
      line = definition.location.start_line + 1 # rubydex counts from 0
      part = owner.sub(/::<[^>]+>\z/, "").split("::").last

      [current_index(program), file_index(definition)].compact.each do |index|
        found = index[[name, line]]&.find do |assignment|
          name.start_with?("$") || (assignment.nesting.last&.split("::")&.last || "Object") == part
        end
        return found if found
      end

      nil
    end

    private

    def current_index(program)
      return unless program

      @current = [program, index(program)] unless @current.first.equal?(program)
      @current.last
    end

    def file_index(definition)
      path = definition.location.to_file_path
      return if path.end_with?(".rbs")

      stat = File.stat(path)
      return if stat.size > MAX_FILE_SIZE

      modified, index = @files[path]
      return index if modified == stat.mtime

      @files.shift if @files.size >= MAX_CACHED_FILES
      (@files[path] = [stat.mtime, index(Prism.parse_file(path).value)]).last
    rescue SystemCallError, Rubydex::Location::NotFileUriError
      # Such as an unsaved buffer
      nil
    end

    # @return [Hash{Array(String, Integer) => Array<Assignment>}] assignments by name and line
    def index(program)
      result = {}
      walk(program, [], []) do |assignment|
        next if assignment.node.is_a?(Prism::LocalVariableWriteNode)

        (result[[assignment.node.name.to_s, assignment.node.location.start_line]] ||= []) << assignment
      end
      result
    end

    def walk(node, nodes, nesting, &block)
      nodes += [node] if SCOPES.include?(node.class)
      nesting += [node.constant_path.slice] if node.is_a?(Prism::ClassNode) || node.is_a?(Prism::ModuleNode)
      yield Assignment.new(node, nodes, nesting) if KINDS.key?(node.class)
      node.compact_child_nodes.each { |child| walk(child, nodes, nesting, &block) }
    end
  end
end
