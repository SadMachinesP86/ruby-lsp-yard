# frozen_string_literal: true

require "test_helper"

# Sends real requests through a ruby-lsp server
class AddonTest < Minitest::Test
  include RubyLsp::TestHelper

  SOURCE = <<~RUBY
    class Address
      # The city's name
      # @return [String]
      def city; end
    end

    class User
      # @return [Address]
      def address; end
    end

    # @return [Object]
    def anything; end

    # @param person [User]
    # @param either [User, Address]
    def call(person, either)
      %s
    end
  RUBY

  def test_definition
    result = request("textDocument/definition", "place = person.address\nplace.ci|ty")
    assert_equal [3], result.map { |link| link.target_range.start.line }
  end

  def test_hover
    assert_match "The city's name", request("textDocument/hover", "person.address.ci|ty").contents.value
  end

  def test_hover_variables
    {
      "pla|ce = person.address" => "place: Address",
      "place = person.address\npla|ce" => "place: Address",
      "all = [person]\na|ll" => "all: Array(User)",
      "[person].each { |one| on|e }" => "one: User",
      "[person].each { i|t }" => "it: User",
      "@pla|ce = person.address" => "@place: Address",
      "@place = person.address\n@pla|ce" => "@place: Address",
      "eithe|r" => "either: User, Address",
    }.each do |body, expected|
      assert_includes request("textDocument/hover", body).contents.value, expected, body
    end
  end

  def test_hover_parameters
    source = "# @param person [Integer]\ndef go(person = 1); end\n['a'].each { |letter| letter }"
    with_server(source) do |server, uri|
      index_core(server)
      { [1, 8] => "person: Integer", [2, 14] => "letter: String" }.each do |(line, character), expected|
        position = { line: line, character: character }
        server.process_message(
          id: 1, method: "textDocument/hover", params: { textDocument: { uri: uri }, position: position },
        )
        assert_includes pop_result(server).response.contents.value, expected
      end
    end
  end

  def test_hover_shows_nothing_if_unknown
    assert_nil request("textDocument/hover", "place = foo\npla|ce")
  end

  def test_completion_on_instance_variable
    assert_includes completions("@place = person.address\n@place.|", trigger: "."), "city"
  end

  def test_completion_with_partial_name
    assert_includes completions("person.address.ci|"), "city"
  end

  def test_completion_directly_after_dot
    assert_includes completions("person.address.|", trigger: "."), "city"
  end

  def test_completion_after_dot_with_code_below
    assert_includes completions("place = person.address\nplace.|\nputs place", trigger: "."), "city"
  end

  def test_completion_after_dot_with_call_below
    assert_includes completions("person.address.|\nfoo(1)", trigger: "."), "city"
  end

  def test_completion_after_dot_in_braces_block
    assert_includes completions("[person].each { |one| one.address.| }", trigger: "."), "city"
  end

  def test_completion_after_dot_in_do_block
    assert_includes completions("[person].map(&:address).each do |place|\n  place.|\nend", trigger: "."), "city"
  end

  def test_completion_of_core_methods
    assert_includes completions("person.address.city.|", trigger: "."), "upcase"
  end

  def test_union_picks_the_member_with_the_method
    result = request("textDocument/definition", "either.ci|ty")
    assert_equal [3], result.map { |link| link.target_range.start.line }
  end

  def test_stock_behaviour_without_the_addon
    assert_empty completions("place = person.address\nplace.ci|", load_addons: false)
  end

  def test_falls_back_to_ruby_lsp_guesses
    assert_includes completions("address.ci|"), "city"
  end

  def test_prefers_a_guess_with_the_method_over_a_documented_type_without_it
    result = request("textDocument/definition", "address = anything\naddress.ci|ty")
    assert_equal [3], result.map { |link| link.target_range.start.line }
  end

  def test_errors_fall_back_to_ruby_lsp
    # LoadError is not a StandardError, so ruby-lsp would not survive it
    [RuntimeError, LoadError].each do |error|
      broken = Object.new
      broken.define_singleton_method(:type_named) { |_name| raise error, "boom" }

      RubyLspYard::Engine.stub(:new, broken) do
        _out, err = capture_io { assert_includes completions("address.ci|"), "city" }
        assert_match "boom", err
      end
    end
  end

  private

  def completions(body, trigger: nil, **options)
    context = trigger ? { triggerKind: 2, triggerCharacter: trigger } : { triggerKind: 1 }
    request("textDocument/completion", body, context: context, **options).map(&:label)
  end

  # The test server doesn't index the workspace, which is what normally adds core classes
  def index_core(server)
    server.global_state.graph.index_all([RBS_CORE])
    server.global_state.graph.resolve
  end

  def request(method, body, load_addons: true, **params)
    source = format(SOURCE, body)
    # The last `|` marks the cursor; earlier ones belong to blocks
    before, _, after = source.rpartition("|")
    position = { line: before.count("\n"), character: before.lines.last.length }

    with_server(before + after, load_addons: load_addons) do |server, uri|
      index_core(server)
      server.process_message(
        id: 1, method: method, params: { textDocument: { uri: uri }, position: position, **params },
      )
      pop_result(server).response
    end
  end
end
