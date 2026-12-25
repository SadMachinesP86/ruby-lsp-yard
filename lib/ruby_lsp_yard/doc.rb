# frozen_string_literal: true

module RubyLspYard
  # A type as written in a tag, not yet resolved to a class.
  #
  # @!attribute [r] name
  #   @return [String]
  # @!attribute [r] params
  #   @return [Array<Array<TypeRef>>] the possible types of each type parameter, e.g. `String` in `Array<String>`
  # @!attribute [r] elements
  #   @return [Array<Array<TypeRef>>, nil] the possible types at each position, for tuples like `Array(String, Symbol)`
  TypeRef = Struct.new(:name, :params, :elements)

  # The types named in one doc comment.
  class Doc
    # @return [Array<Overload>] one for each `@overload` tag
    attr_reader :overloads

    # @param tags [Array<YARD::Tags::Tag>]
    # @param overloads [Array<Overload>]
    # @yieldparam type [String] a type as written in a tag
    # @yieldreturn [Array<TypeRef>]
    def initialize(tags, overloads: [], &parse_type)
      @tags = tags
      @overloads = overloads
      @parse_type = parse_type
    end

    # @return [Array<TypeRef>, nil] nil if there is no `@return` tag with types
    def return_types
      union(tagged("return"))
    end

    # @param name [String, Symbol] parameter name
    # @return [Array<TypeRef>, nil] nil if there is no matching `@param` tag with types
    def param_types(name)
      union(tagged("param").select { |tag| tag.name&.delete("*&:") == name.to_s })
    end

    # @return [Array<Array<TypeRef>>, nil] types of each `@yieldparam` in order, nil if there are none
    def yield_types
      params = tagged("yieldparam")
      params.map { |tag| union([tag]) || [] } unless params.empty?
    end

    # @param name [String, Symbol] variable name
    # @param named_only [Boolean] whether to skip `@type` tags that don't say which variable they mean
    # @return [Array<TypeRef>, nil] nil if there is no matching `@type` tag
    def variable_types(name, named_only: false)
      union(tagged("type").select { |tag| tag.name == name.to_s || (tag.name.nil? && !named_only) })
    end

    # @return [Boolean] whether the method is documented to take a block
    def block?
      %w[yield yieldparam yieldreturn].any? { |name| tagged(name).any? }
    end

    private

    def tagged(name)
      @tags.select { |tag| tag.tag_name == name }
    end

    def union(tags)
      types = tags.flat_map { |tag| tag.types || [] }
      types.flat_map(&@parse_type) unless types.empty?
    end
  end

  # One `@overload` tag: a signature with documentation of its own.
  class Overload < Doc
    # @return [Prism::ParametersNode, nil] nil if there are none or the signature isn't valid Ruby
    attr_reader :parameters

    # @param signature [String] e.g. `foo(a, b = nil)`
    def initialize(signature, tags, &parse_type)
      super(tags, &parse_type)
      list = signature[/\A[^\s(]*\s*(\(.*\))/m, 1]
      result = Prism.parse("def _#{list}; end")
      @valid = result.success?
      @parameters = result.value.statements.body.first.parameters if @valid
      @block = signature.match?(/[{&]/)
    end

    # @return [Boolean] whether {#parameters} can be relied on
    def valid?
      @valid
    end

    def block?
      @block || super
    end
  end
end
