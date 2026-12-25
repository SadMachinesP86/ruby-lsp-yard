# frozen_string_literal: true

module RubyLspYard
  # An instance of a class or module, or (when `singleton` is true) the class or module object itself.
  #
  # The flag exists because rubydex only creates singleton classes that have members, so `Foo` may have none.
  #
  # @!attribute [r] declaration
  #   @return [Rubydex::Namespace]
  # @!attribute [r] singleton
  #   @return [Boolean]
  Type = Struct.new(:declaration, :singleton) do
    # @return [String] the name ruby-lsp and rubydex use, e.g. `Foo::Bar` or `Foo::Bar::<Bar>`
    def name
      return declaration.name unless singleton

      "#{declaration.name}::<#{declaration.name.split("::").last}>"
    end

    # @return [Type]
    def instance
      Type.new(declaration, false)
    end

    # @param method_name [String, Symbol]
    # @return [Array<Rubydex::Declaration>] every implementation, nearest first
    def methods_named(method_name)
      lookup_chain.filter_map { |namespace| namespace.member("#{method_name}()") }
    end

    private

    def lookup_chain
      return declaration.ancestors.to_a unless singleton
      return declaration.singleton_class.ancestors.to_a if declaration.singleton_class

      declaration.ancestors.filter_map { |ancestor| ancestor.singleton_class if ancestor.is_a?(Rubydex::Class) }
    end
  end
end
