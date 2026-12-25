# frozen_string_literal: true

require "test_helper"

class DocTypesTest < Minitest::Test
  def setup
    @docs = RubyLspYard::DocTypes.new
  end

  def test_return_types
    assert_equal ["Foo", "nil"], names(@docs.return_types(["# Text", "#", "# @return [Foo, nil] a foo"]))
  end

  def test_type_parameters
    ref = @docs.return_types(["# @return [Array<Foo::Bar>]"]).first
    assert_equal ["Array", [["Foo::Bar"]]], [ref.name, ref.params.map { |refs| names(refs) }]
  end

  def test_hash_syntax
    ref = @docs.return_types(["# @return [Hash{Symbol, String => Array<Foo>}]"]).first
    assert_equal [["Symbol", "String"], ["Array"]], ref.params.map { |refs| names(refs) }
  end

  def test_tuple
    ref = @docs.return_types(["# @return [Array(Foo, Bar)]"]).first
    assert_equal [["Foo"], ["Bar"]], ref.elements.map { |refs| names(refs) }
  end

  def test_multiple_return_tags_form_a_union
    assert_equal ["Foo", "Bar"], names(@docs.return_types(["# @return [Foo] if x", "# @return [Bar] otherwise"]))
  end

  def test_param_types
    comments = ["# @param a [Foo]", "# @param [Bar] b", "# @param *c [Baz]"]
    assert_equal [["Foo"], ["Bar"], ["Baz"]], %w[a b c].map { |name| names(@docs.param_types(comments, name)) }
  end

  def test_missing_tags
    assert_nil @docs.return_types([])
    assert_nil @docs.return_types(["# Just text"])
    assert_nil @docs.param_types(["# @param a [Foo]"], "b")
  end

  def test_invalid_types_are_ignored
    assert_empty @docs.return_types(["# @return [Array<]"])
  end

  # YARD needs the irb gem for overload signatures on Ruby 4, and it isn't in this bundle
  def test_overload_does_not_hide_other_tags
    comments = ["# @overload foo(a)", "#   @param a [Bar]", "#   @return [Bar]", "# @return [Foo]"]
    assert_equal ["Foo"], names(@docs.return_types(comments))
  end

  # Anything written to the STDOUT constant would corrupt the language server's protocol stream
  def test_malformed_comments_write_nothing_to_stdout
    script = <<~RUBY
      require "ruby_lsp_yard"
      RubyLspYard::DocTypes.redirect_yard_logger
      YARD::Logger.instance.warn("direct warning")
      RubyLspYard::DocTypes.new.return_types(["# @bogus", "# @param", "# @return [Foo"])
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
