# frozen_string_literal: true

require "test_helper"

class DocTypesTest < Minitest::Test
  def setup
    @docs = RubyLspYard::DocTypes.new
  end

  def test_return_types
    assert_equal ["Foo", "nil"], names(@docs.read(["# Text", "#", "# @return [Foo, nil] a foo"]).return_types)
  end

  def test_type_parameters
    ref = @docs.read(["# @return [Array<Foo::Bar>]"]).return_types.first
    assert_equal ["Array", [["Foo::Bar"]]], [ref.name, ref.params.map { |refs| names(refs) }]
  end

  def test_hash_syntax
    ref = @docs.read(["# @return [Hash{Symbol, String => Array<Foo>}]"]).return_types.first
    assert_equal [["Symbol", "String"], ["Array"]], ref.params.map { |refs| names(refs) }
  end

  def test_tuple
    ref = @docs.read(["# @return [Array(Foo, Bar)]"]).return_types.first
    assert_equal [["Foo"], ["Bar"]], ref.elements.map { |refs| names(refs) }
  end

  def test_multiple_return_tags_form_a_union
    assert_equal ["Foo", "Bar"], names(@docs.read(["# @return [Foo] if x", "# @return [Bar] otherwise"]).return_types)
  end

  def test_param_types
    comments = ["# @param a [Foo]", "# @param [Bar] b", "# @param *c [Baz]"]
    assert_equal [["Foo"], ["Bar"], ["Baz"]], %w[a b c].map { |name| names(@docs.read(comments).param_types(name)) }
  end

  def test_variable_types
    comments = ["# @type [Foo]", "# @type b [Bar]"]
    assert_equal ["Foo"], names(@docs.read(comments).variable_types("a"))
    assert_equal ["Foo", "Bar"], names(@docs.read(comments).variable_types("b"))
    assert_equal ["Bar"], names(@docs.read(comments).variable_types("b", named_only: true))
    assert_equal ["Foo"], names(@docs.read(["# @type [Foo] some words"]).variable_types("a"))
    assert_equal ["Hash"], names(@docs.read(["# @type Hash{Symbol => Foo}"]).variable_types("a"))
  end

  def test_missing_tags
    assert_nil @docs.read([]).return_types
    assert_nil @docs.read(["# Just text"]).return_types
    assert_nil @docs.read(["# @param a [Foo]"]).param_types("b")
  end

  def test_invalid_types_are_ignored
    assert_empty @docs.read(["# @return [Array<]"]).return_types
  end

  # YARD needs the irb gem for overload signatures on Ruby 4, and it isn't in this bundle
  def test_overload_does_not_hide_other_tags
    comments = ["# @overload foo(a)", "#   @param a [Bar]", "#   @return [Bar]", "# @return [Foo]"]
    assert_equal ["Foo"], names(@docs.read(comments).return_types)
  end

  def test_overloads
    comments = [
      "# @overload foo(a, b = nil)", "#   Text", "#   @param a [Bar]", "#   @return [Baz]",
      "# @overload foo { |x| }", "# @overload foo(a b)", "# @overload"
    ]
    first, second, third, fourth = @docs.read(comments).overloads
    assert_equal [["Bar"], ["Baz"]], [names(first.param_types("a")), names(first.return_types)]
    assert_equal [1, 1], [first.parameters.requireds.size, first.parameters.optionals.size]
    assert_equal [false, true], [first.block?, second.block?]
    assert_equal [true, true, false], [first, second, third].map(&:valid?)
    assert_nil second.return_types
    assert_nil fourth&.return_types
  end

  # Anything written to the STDOUT constant would corrupt the language server's protocol stream
  def test_malformed_comments_write_nothing_to_stdout
    script = <<~RUBY
      require "ruby_lsp_yard"
      RubyLspYard::DocTypes.redirect_yard_logger
      YARD::Logger.instance.warn("direct warning")
      RubyLspYard::DocTypes.new.read(["# @bogus", "# @param", "# @return [Foo"]).return_types
    RUBY
    lib = File.expand_path("../lib", __dir__)
    out = IO.popen([RbConfig.ruby, "-I", lib, "-e", script], err: File::NULL, &:read)
    assert_empty out
    assert_predicate $?, :success?
  end

  private

  def names(refs)
    refs.map(&:name)
  end
end
