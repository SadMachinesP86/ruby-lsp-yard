# frozen_string_literal: true

module RubyLspYard
  # An instance of a class or module, or (when `singleton` is true) the class or module object itself.
  #
  # The flag exists because rubydex only creates singleton classes that have members, so `Foo` may have none.
  class Type
    # @return [Rubydex::Namespace]
    attr_reader :declaration

    # @return [Boolean]
    attr_reader :singleton

    # @return [Array<Array<Type>>] the possible types of each type parameter, e.g. of `K` and `V` for a Hash
    attr_reader :args

    # @return [Array<Array<Type>>, nil] the possible types at each position, for arrays of known length
    attr_reader :elements

    # @param declaration [Rubydex::Namespace]
    # @param singleton [Boolean]
    # @param args [Array<Array<Type>>]
    # @param elements [Array<Array<Type>>, nil]
    def initialize(declaration, singleton: false, args: [], elements: nil)
      @declaration = declaration
      @singleton = singleton
      @args = args
      @elements = elements
    end

    # @return [String] the name ruby-lsp and rubydex use, e.g. `Foo::Bar` or `Foo::Bar::<Bar>`
    def name
      return declaration.name unless singleton

      "#{declaration.name}::<#{declaration.name.split("::").last}>"
    end

    # @return [String] the name with type parameters in YARD syntax, for people to read
    def to_s
      return "Class<#{declaration.name}>" if singleton
      return "#{name}(#{elements.map { |types| union(types) }.join(", ")})" if elements&.any?
      return name if args.all?(&:empty?)
      return "#{name}{#{union(args[0])} => #{union(args[1])}}" if name == "Hash" && args.size == 2

      "#{name}<#{args.map { |types| union(types) }.join(", ")}>"
    end

    # @return [Type]
    def instance
      Type.new(declaration)
    end

    # @param method_name [String, Symbol]
    # @return [Array<Rubydex::Declaration>] every implementation, nearest first
    def methods_named(method_name)
      lookup_chain.filter_map { |namespace| namespace.member("#{method_name}()") }
    end

    # @return [Array<Rubydex::Namespace>] where Ruby looks for methods, in order
    def lookup_chain
      return declaration.ancestors.to_a unless singleton

      owner = declaration
      unless owner.singleton_class
        owner = declaration.ancestors.find { |ancestor| ancestor.is_a?(Rubydex::Class) && ancestor.singleton_class }
      end
      owner ? owner.singleton_class.ancestors.to_a : []
    end

    # @return [Boolean]
    def ==(other)
      other.is_a?(Type) && name == other.name && args == other.args && elements == other.elements
    end
    alias eql? ==

    # @return [Integer]
    def hash
      [name, args, elements].hash
    end

    private

    def union(types)
      types.empty? ? "Object" : types.join("|")
    end
  end
end
