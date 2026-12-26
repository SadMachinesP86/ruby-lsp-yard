# frozen_string_literal: true

module RubyLspYard
  # Translates between RBS types and {Type}.
  #
  # `bindings` maps type variable names, such as `:E`, to the types they stand for. Anything without a useful class, such
  # as `void`, `untyped`, interfaces and unbound variables, becomes an empty array.
  class RbsConverter
    MAX_DEPTH = 10

    # @param library [RbsLibrary]
    # @yieldparam name [String] class name
    # @yieldreturn [Rubydex::Namespace, nil]
    def initialize(library, &find_declaration)
      @library = library
      @find_declaration = find_declaration
    end

    # @param type [RBS::Types::t]
    # @param self_type [Type]
    # @param bindings [Hash{Symbol => Array<Type>}]
    # @return [Array<Type>]
    def convert(type, self_type, bindings, depth = 0)
      return [] if depth > MAX_DEPTH

      nested = ->(inner) { convert(inner, self_type, bindings, depth + 1) }

      case type
      when RBS::Types::ClassInstance
        build(type.name, args: type.args.map(&nested))
      when RBS::Types::ClassSingleton
        build(type.name, singleton: true)
      when RBS::Types::Bases::Self
        [self_type]
      when RBS::Types::Bases::Instance
        [self_type.singleton ? self_type.instance : self_type]
      when RBS::Types::Bases::Class
        [Type.new(self_type.declaration, singleton: true)]
      when RBS::Types::Bases::Bool
        build("TrueClass") + build("FalseClass")
      when RBS::Types::Variable
        bindings.fetch(type.name, [])
      when RBS::Types::Optional
        nested.call(type.type)
      when RBS::Types::Union, RBS::Types::Intersection
        type.types.flat_map(&nested).uniq
      when RBS::Types::Tuple
        elements = type.types.map(&nested)
        build("Array", args: [elements.flatten.uniq], elements: elements)
      when RBS::Types::Record
        build("Hash", args: [build("Symbol"), type.all_fields.values.flat_map { |field, _| nested.call(field) }.uniq])
      when RBS::Types::Literal
        build(type.literal.class.name)
      when RBS::Types::Proc
        build("Proc")
      when RBS::Types::Alias
        nested.call(@library.expand_alias(type))
      else
        []
      end
    end

    # Works out what type variables in `type` must be for it to describe `actual`, and adds them to `bindings`.
    #
    # @param type [RBS::Types::t]
    # @param actual [Array<Type>]
    # @param bindings [Hash{Symbol => Array<Type>}]
    # @return [void]
    def bind(type, actual, bindings, depth = 0)
      return if actual.empty? || depth > MAX_DEPTH

      case type
      when RBS::Types::Variable
        bindings[type.name] = bindings.fetch(type.name, []) | actual
      when RBS::Types::ClassInstance
        matching(type, actual).each do |match|
          type.args.zip(match.args) { |arg, types| bind(arg, types || [], bindings, depth + 1) }
        end
      when RBS::Types::Interface
        # Covers `_Each[X]`, `_ToAry[X]`, `_ToHash[K, V]` and so on, whose parameters match those of the class passed
        actual.each do |match|
          next unless match.args.size == type.args.size

          type.args.zip(match.args) { |arg, types| bind(arg, types, bindings, depth + 1) }
        end
      when RBS::Types::Tuple
        actual.each do |match|
          type.types.zip(match.elements || []) { |inner, types| bind(inner, types || [], bindings, depth + 1) }
        end
      when RBS::Types::Optional
        bind(type.type, actual, bindings, depth + 1)
      when RBS::Types::Union
        # In `Array[U] | U`, only what isn't an Array belongs to the bare `U`
        variables, others = type.types.partition { |inner| inner.is_a?(RBS::Types::Variable) }
        others.each { |inner| bind(inner, actual, bindings, depth + 1) }
        rest = actual - others.grep(RBS::Types::ClassInstance).flat_map { |inner| matching(inner, actual) }
        variables.each { |inner| bind(inner, rest, bindings, depth + 1) }
      when RBS::Types::Alias
        bind(@library.expand_alias(type), actual, bindings, depth + 1)
      end
    end

    private

    def matching(type, actual)
      name = type.name.to_s.delete_prefix("::")
      actual.select { |candidate| !candidate.singleton && candidate.declaration.name == name }
    end

    def build(name, **options)
      declaration = @find_declaration.call(name.to_s)
      declaration ? [Type.new(declaration, **options)] : []
    end
  end
end
