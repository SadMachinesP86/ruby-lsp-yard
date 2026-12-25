# frozen_string_literal: true

require "yard"

module RubyLspYard
  # Turns raw doc comments into the types named by their YARD tags.
  #
  # Results are cached by comment text, so an edited comment is simply a different key and nothing needs invalidating.
  class DocTypes
    # A type as written in a tag, not yet resolved to a class.
    #
    # @!attribute [r] name
    #   @return [String]
    # @!attribute [r] params
    #   @return [Array<Array<TypeRef>>] the possible types of each type parameter, e.g. `String` in `Array<String>`
    # @!attribute [r] elements
    #   @return [Array<Array<TypeRef>>, nil] the possible types at each position, for tuples like `Array(String, Symbol)`
    TypeRef = Struct.new(:name, :params, :elements)

    # Keeps YARD from parsing the signature in `@overload`. On Ruby 4 that needs the `irb` gem, and without it YARD raises
    # a LoadError and we would lose every other tag in the comment.
    #
    # @private
    class TagLibrary < YARD::Tags::Library
      def overload_tag(text)
        YARD::Tags::Tag.new("overload", text)
      end
    end

    MAX_CACHED_COMMENTS = 5_000

    # @private
    PARSER = YARD::Tags::TypesExplainer.const_get(:Parser)

    # YARD's logger writes to the `STDOUT` constant by default. In a language server that is the protocol stream, so a
    # warning about a malformed comment would corrupt it.
    #
    # @return [void]
    def self.redirect_yard_logger
      YARD::Logger.instance($stderr).io = $stderr
    end

    def initialize
      @tags = {}
    end

    # @param comments [Array<String>] comment lines, including the leading `#`
    # @return [Array<TypeRef>, nil] nil if there is no `@return` tag with types
    def return_types(comments)
      types_for(comments) { |tag| tag.tag_name == "return" }
    end

    # @param comments [Array<String>] comment lines, including the leading `#`
    # @param name [String] parameter name
    # @return [Array<TypeRef>, nil] nil if there is no matching `@param` tag with types
    def param_types(comments, name)
      types_for(comments) { |tag| tag.tag_name == "param" && tag.name&.delete("*&:") == name }
    end

    # @param comments [Array<String>] comment lines, including the leading `#`
    # @return [Array<Array<TypeRef>>, nil] types of each `@yieldparam` in order, nil if there are none
    def yield_types(comments)
      return if comments.empty?

      found = tags(comments.join("\n")).select { |tag| tag.tag_name == "yieldparam" }
      found.map { |tag| (tag.types || []).flat_map { |type| parse_type(type) } } unless found.empty?
    end

    private

    def types_for(comments, &matcher)
      return if comments.empty?

      types = tags(comments.join("\n")).select(&matcher).flat_map { |tag| tag.types || [] }
      types.flat_map { |type| parse_type(type) } unless types.empty?
    end

    def tags(text)
      return @tags[text] if @tags.key?(text)

      @tags.clear if @tags.size >= MAX_CACHED_COMMENTS
      @tags[text] = parse_tags(text)
    end

    def parse_tags(text)
      return [] unless text.include?("@")

      docstring = text.gsub(/^[ \t]*#+ ?/, "")
      YARD::Logger.instance.enter_level(YARD::Logger::FATAL) { YARD::DocstringParser.new(TagLibrary.new).parse(docstring).tags }
    rescue StandardError, ScriptError
      []
    end

    def parse_type(string)
      PARSER.parse(string).flat_map { |node| convert(node) }
    rescue StandardError, ScriptError
      # YARD signals unparsable types with SyntaxError, which is a ScriptError
      []
    end

    # `TypesExplainer` nodes are private to YARD; this is the only place that knows their shape.
    #
    # @return [Array<TypeRef>]
    def convert(node)
      case node
      when YARD::Tags::TypesExplainer::HashCollectionType
        [TypeRef.new(node.name, [node.key_types, node.value_types].map { |types| convert_all(types) })]
      when YARD::Tags::TypesExplainer::FixedCollectionType
        elements = node.types.map { |type| convert(type) }
        [TypeRef.new(node.name, [elements.flatten.uniq], elements)]
      else
        members = node.respond_to?(:types) ? node.types : []
        # Unions in brackets and intersections have no name of their own
        return convert_all(members) unless node.name

        [TypeRef.new(node.name, members.map { |member| convert(member) })]
      end
    end

    def convert_all(nodes)
      nodes.flat_map { |node| convert(node) }
    end
  end
end
