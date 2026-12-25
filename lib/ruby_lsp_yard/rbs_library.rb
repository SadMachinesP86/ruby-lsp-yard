# frozen_string_literal: true

require "rbs"

module RubyLspYard
  # Method signatures of Ruby's core and standard library, from the `rbs` gem.
  #
  # rubydex indexes the same files but does not keep return types, block types or type parameters.
  class RbsLibrary
    class << self
      # The signatures never change while running and take about half a second to load, so one copy is shared.
      #
      # @return [RbsLibrary]
      def shared
        @shared ||= new
      end
    end

    def initialize
      @mutex = Mutex.new
      @definitions = {}
    end

    # Loads the signatures if that hasn't happened yet. Safe to call from another thread.
    #
    # @return [void]
    def load
      builder
    end

    # @param namespace [Rubydex::Namespace]
    # @return [RBS::Definition, nil] includes inherited methods; nil for anything outside core and stdlib
    def definition(namespace)
      name = namespace.name
      return @definitions[name] if @definitions.key?(name)

      @definitions[name] = build_definition(namespace)
    end

    # @param name [String]
    # @return [Integer, nil] number of type parameters
    def arity(name)
      builder.env.class_decls[type_name(name)]&.type_params&.size
    end

    # @param name [String] name of a constant or, with the leading `$`, a global variable
    # @return [RBS::Types::t, nil]
    def value_type(name)
      declarations = name.start_with?("$") ? builder.env.global_decls : builder.env.constant_decls
      declarations[name.start_with?("$") ? name.to_sym : type_name(name)]&.decl&.type
    end

    # @param type [RBS::Types::Alias]
    # @return [RBS::Types::t]
    def expand_alias(type)
      builder.expand_alias2(type.name, type.args)
    end

    private

    def build_definition(namespace)
      singleton = namespace.is_a?(Rubydex::SingletonClass)
      name = type_name(singleton ? namespace.attached_class.name : namespace.name)
      return unless builder.env.class_decls.key?(name)

      singleton ? builder.build_singleton(name) : builder.build_instance(name)
    rescue RBS::BaseError
      nil
    end

    def type_name(name)
      RBS::TypeName.parse("::#{name}")
    end

    def builder
      @builder || @mutex.synchronize { @builder ||= RBS::DefinitionBuilder.new(env: environment) }
    end

    def environment
      build_environment(Dir.children(RBS::Repository::DEFAULT_STDLIB_ROOT))
    rescue RBS::BaseError
      # One bad library should not cost us the core classes
      build_environment([])
    end

    def build_environment(libraries)
      loader = RBS::EnvironmentLoader.new
      libraries.each { |library| loader.add(library: library, version: nil) }
      RBS::Environment.from_loader(loader).resolve_type_names
    end
  end
end
