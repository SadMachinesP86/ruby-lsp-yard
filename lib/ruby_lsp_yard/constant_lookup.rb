# frozen_string_literal: true

module RubyLspYard
  # Finds the class or module a constant name refers to.
  #
  # `Rubydex::Graph#resolve_constant` misses names that aren't written the same way somewhere in the indexed code, which
  # is common for names in comments. Looking up fully qualified names always works, so this applies Ruby's rules to those.
  class ConstantLookup
    # @param graph [Rubydex::Graph]
    def initialize(graph)
      @graph = graph
    end

    # @param name [String] e.g. `Foo`, `Foo::Bar` or `::Foo`
    # @param nesting [Array<String>] enclosing class and module names, outermost first
    # @return [Rubydex::Namespace, nil]
    def find(name, nesting)
      nesting = [] if name.start_with?("::")
      name = name.delete_prefix("::")
      first, *rest = name.split("::")

      each_candidate(first, nesting) do |candidate|
        found = rest.reduce(candidate) { |namespace, part| namespace && member(namespace, part) }
        return found if found
      end

      # Handles nestings whose parts are relative, like `class Foo::Bar` inside an unrelated module
      namespace(@graph.resolve_constant(name, nesting))
    end

    # @param name [String]
    # @param nesting [Array<String>]
    # @return [Rubydex::Constant, Rubydex::Todo, nil] a constant that holds, or may hold, a value rather than a class
    def find_value(name, nesting)
      nesting = [] if name.start_with?("::")
      *path, last = name.delete_prefix("::").split("::")
      return value_in(find(path.join("::"), nesting), last) if path.any?

      nesting.size.downto(1) do |size|
        scope = namespace(@graph[nesting.first(size).join("::")])
        found = scope && value_in(scope, last)
        return found if found
      end

      value(@graph[last])
    end

    # @param name [String] with the leading `$`
    # @return [Rubydex::GlobalVariable, nil]
    def find_global(name)
      declaration = @graph[name]
      declaration if declaration.is_a?(Rubydex::GlobalVariable)
    end

    private

    def value_in(namespace, name)
      namespace&.ancestors&.each do |ancestor|
        found = value(@graph["#{ancestor.name}::#{name}"])
        return found if found
      end

      nil
    end

    def value(declaration)
      declaration if declaration.is_a?(Rubydex::Constant) || declaration.is_a?(Rubydex::Todo)
    end

    # Yields what `name` could mean: in each enclosing scope, then inherited by the innermost one, then at the top level
    def each_candidate(name, nesting)
      scopes = nesting.size.downto(1).map { |size| nesting.first(size).join("::") }
      scopes.each do |scope|
        found = namespace(@graph["#{scope}::#{name}"])
        yield found if found
      end

      innermost = scopes.first && namespace(@graph[scopes.first])
      found = innermost && member(innermost, name)
      yield found if found

      found = namespace(@graph[name])
      yield found if found
    end

    def member(namespace, name)
      namespace.ancestors.each do |ancestor|
        # Object holds every top-level constant, but `Foo::String` doesn't mean `String`
        next if ancestor.name == "Object" && namespace.name != "Object"

        found = namespace(@graph["#{ancestor.name}::#{name}"])
        return found if found
      end

      nil
    end

    def namespace(declaration)
      declaration = declaration.target if declaration.is_a?(Rubydex::ConstantAlias)
      declaration if declaration.is_a?(Rubydex::Namespace)
    end
  end
end
