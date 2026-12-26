# frozen_string_literal: true

require "yard"

module RubyLspYard
  # Reads YARD tags in raw doc comments.
  #
  # Results are cached by comment text, so an edited comment is simply a different key and nothing needs invalidating.
  class DocTypes
    # @private
    class TagLibrary < YARD::Tags::Library
      # Keeps YARD from parsing the signature. On Ruby 4 that needs the `irb` gem, and without it YARD raises a LoadError
      # and we would lose every other tag in the comment.
      def overload_tag(text)
        YARD::Tags::Tag.new("overload", text)
      end

      # Solargraph's tag for variables: `@type [Foo]` or `@type name [Foo]`. The brackets are sometimes forgotten.
      def type_tag(text)
        name, types = text.match(/\A(?:([@$]*\w+)\s+(?=\[))?(.*)/m).captures
        types = types.start_with?("[") ? factory.parse_tag_with_types("type", types).types : [types.lines.first&.strip]
        YARD::Tags::Tag.new("type", "", types&.compact, name)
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
      @docs = {}
    end

    # @param comments [Array<String>] comment lines, including the leading `#`
    # @return [Doc]
    def read(comments)
      text = comments.join("\n")
      return @docs[text] if @docs.key?(text)

      @docs.clear if @docs.size >= MAX_CACHED_COMMENTS
      @docs[text] = build(parse_tags(text.gsub(/^[ \t]*#+ ?/, "")))
    end

    private

    def build(tags)
      overloads = tags.select { |tag| tag.tag_name == "overload" }.map do |tag|
        signature, content = tag.text.split("\n", 2)
        Overload.new(signature.to_s, parse_tags(content.to_s)) { |type| parse_type(type) }
      end

      Doc.new(tags, overloads: overloads) { |type| parse_type(type) }
    end

    # @param docstring [String] without the leading `#`
    def parse_tags(docstring)
      return [] unless docstring.include?("@")

      YARD::Logger.instance.enter_level(YARD::Logger::FATAL) do
        YARD::DocstringParser.new(TagLibrary.new).parse(docstring).tags
      end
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
