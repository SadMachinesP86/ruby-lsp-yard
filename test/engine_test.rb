# frozen_string_literal: true

require "test_helper"

class EngineTest < Minitest::Test
  MODELS = <<~RUBY
    class Address
      # @return [String]
      def city; end
    end

    class User
      # @return [Address]
      attr_reader :address

      # @return [User]
      def self.find; end

      # @return [self]
      def touch; end

      # @return [Address, nil]
      def old_address; end

      # @return [Class<Address>]
      def address_class; end

      # @return [Boolean]
      def admin?; end

      # @return [::Address]
      def absolute; end

      def undocumented; end

      # Undocumented, and named like private methods in Kernel
      def select; end
      def open; end

      # @return [Array<User>]
      def friends; end

      # @return [Hash{Symbol => Address}]
      def places; end

      # @return [Array(Address, Integer)]
      def pair; end

      # @return [Array<Address, User>]
      def mixed; end

      def to_s; end

      # @overload lookup(key)
      #   @param key [Symbol]
      #   @return [Address]
      # @overload lookup(key)
      #   @param key [Integer]
      #   @return [Admin]
      # @overload lookup(key, count)
      #   @return [Array<Address>]
      # @overload lookup
      #   @yieldparam found [User]
      #   @return [Integer]
      # @return [String]
      def lookup(*args); end

      # @yieldparam place [Address]
      # @yieldparam count [Integer]
      def visit; end
    end

    class Team
      include Enumerable

      # @yieldparam member [User]
      def each; end
    end

    class Admin < User
      def touch; end
      def old_address; end
    end
  RUBY

  def test_param = assert_infers("User", "x.name|")
  def test_chain = assert_infers("Address", "x.address.name|")
  def test_long_chain = assert_infers("String", "x.address.city.name|")
  def test_safe_navigation = assert_infers("Address", "x&.address&.name|")
  def test_assignment = assert_infers("Address", "a = x.address\na.name|")
  def test_assignment_chain = assert_infers("String", "a = x.address\nb = a.city\nb.name|")
  def test_reassignment_uses_closest = assert_infers("Address", "a = x\na = x.address\na.name|")
  def test_reassigned_from_itself = assert_infers("Address", "x = x.address\nx.name|")
  def test_ignores_later_assignment = assert_infers("User", "x.name|\nx = 1")
  def test_or_assignment = assert_infers("User, Address", "x ||= Address.new\nx.name|")
  def test_or = assert_infers("Address, User", "a = x.old_address || User.new\na.name|")
  def test_ternary = assert_infers("Address, User", "a = y ? Address.new : x\na.name|")
  def test_nil_is_dropped = assert_infers("Address", "x.old_address.name|")
  def test_new = assert_infers("Address", "Address.new.name|")
  def test_singleton_method = assert_infers("Address", "User.find.address.name|")
  def test_self_return = assert_infers("User", "x.touch.name|")
  def test_self_return_keeps_subclass = assert_infers("Admin", "Admin.new.touch.name|")
  def test_class_of = assert_infers("Class<Address>", "x.address_class.name|")
  def test_class_of_new = assert_infers("Address", "x.address_class.new.name|")
  def test_boolean = assert_infers("TrueClass, FalseClass", "x.admin?.name|")
  def test_absolute_name = assert_infers("Address", "x.absolute.name|")
  def test_inherits_documentation = assert_infers("Address", "Admin.new.old_address.name|")
  def test_undocumented = assert_infers("", "x.undocumented.name|")
  def test_unknown_method = assert_infers("", "x.nope.name|")
  def test_undocumented_param = assert_infers("", "y.name|")
  def test_implicit_self = assert_infers("Address", "helper.name|")
  def test_default_value = assert_infers("Address", "opt.name|")
  def test_rest_parameter = assert_infers("Array", "rest.name|")
  def test_destructuring_hides_param = assert_infers("", "x, y = foo\nx.name|")
  def test_self_referential_loop = assert_infers("", "a = a\na.name|")
  def test_multibyte_source = assert_infers("Address", "a = x.address # é 日本\n'日本'; a.name|")

  # @type
  def test_inline_type = assert_infers("Address", "# @type [Address]\na = foo\na.name|")
  def test_inline_type_with_other_comments
    assert_infers("Address", "# Explains things\n# @type [Address]\n# rubocop:disable Foo\na = foo\na.name|")
  end
  def test_inline_type_overrides_inferred = assert_infers("Admin", "# @type [Admin]\na = x\na.name|")
  def test_inline_type_must_be_adjacent = assert_infers("User", "# @type [Admin]\n\na = x\na.name|")
  def test_inline_type_for_named_variable = assert_infers("Address", "# @type b [Address]\na, b = foo\nb.name|")
  def test_inline_type_for_other_variable = assert_infers("User", "# @type b [Address]\na = x\na.name|")
  def test_undefined_inline_type_is_ignored = assert_infers("User", "# @type [undefined]\na = x\na.name|")

  # Destructuring and other assignments
  def test_destructuring_values = assert_infers("Address", "a, b = x, x.address\nb.name|")
  def test_destructuring_tuple = assert_infers("Integer", "a, b = x.pair\nb.name|")
  def test_destructuring_array = assert_infers("User", "a, b = x.friends\nb.name|")
  def test_destructuring_splat = assert_infers("Array<User>", "a, *b = x.friends\nb.name|")
  def test_nested_destructuring_assignment = assert_infers("Address", "(a, b), c = [x, x.address], 1\nb.name|")
  def test_swap = assert_infers("Address", "a = x\nb = x.address\na, b = b, a\na.name|")
  def test_rescue = assert_infers("ArgumentError, KeyError", "begin; rescue ArgumentError, KeyError => e; e.name|; end")
  def test_bare_rescue = assert_infers("StandardError", "begin; rescue => e; e.name|; end")
  def test_operator_assignment = assert_infers("Integer", "a = 1\na += 1\na.name|")

  # Instance, class and global variables, and constants
  def test_instance_variable_in_same_method = assert_infers("Address", "@a = x.address\n@a.name|")
  def test_instance_variable_from_block = assert_infers("Address", "foo { @a = x.address }\n@a.name|")
  def test_instance_variable_from_initialize
    assert_infers_variable("User", "@user.name|", "def initialize(user)\n @user = user\nend", "# @param user [User]")
  end
  def test_instance_variable_documented = assert_infers_variable("Admin", "@a.name|", "def go\n # @type [Admin]\n @a = foo\nend")
  def test_instance_variable_with_return_tag
    assert_infers_variable("Admin", "@a.name|", "def go\n # @return [Admin]\n @a = foo\nend")
  end
  def test_instance_variable_memoized = assert_infers_variable("Address", "@a.name|", "def go = @a ||= Address.new")
  def test_instance_variable_prefers_documentation
    assert_infers_variable("User", "@a.name|", "def go\n @a = Admin.new\nend\ndef stop\n # @type [User]\n @a = nil\nend")
  end
  def test_instance_variable_union
    assert_infers_variable("User, Address", "@a.name|", "def go\n @a = User.new\nend\ndef stop\n @a = Address.new\n @a = nil\nend")
  end
  def test_instance_variable_ignores_vague_assignment
    assert_infers_variable("Array(User)", "@a.name|", "def go\n @a = []\nend\ndef stop\n @a = [User.new]\nend")
  end
  def test_instance_variable_from_documented_attribute
    assert_infers_variable("Address", "@place.name|", "# @return [Address]\nattr_reader :place\ndef go\n @place = foo\nend")
  end
  def test_attribute_from_instance_variable
    assert_infers_variable("Address", "place.name|", "attr_reader :place\ndef initialize\n @place = Address.new\nend")
  end
  def test_self_referential_instance_variable
    assert_infers_variable("", "@a.name|", "attr_reader :a\ndef go\n @a = a\nend\ndef stop\n @a = @a\nend")
  end
  def test_class_level_instance_variable_is_separate
    assert_infers_variable("", "@a.name|", "@a = User.new\ndef self.go\n @a = User.new\nend")
  end
  def test_class_variable = assert_infers_variable("User", "@@a.name|", "@@a = User.new")
  def test_global_variable = assert_infers_variable("User", "$a.name|", "def go = $a = User.new")
  def test_core_global = assert_infers("IO", "$stdout.name|")
  def test_constant = assert_infers_variable("User", "OWNER.name|", "OWNER = User.new")
  def test_documented_constant = assert_infers_variable("User", "OWNER.name|", "# @type [User]\nOWNER = foo")
  def test_qualified_constant = assert_infers_variable("User", "::Thing::OWNER.name|", "OWNER = User.new")
  def test_core_constant = assert_infers("String", "ARGV.first.name|")
  def test_struct_class_is_not_a_struct = assert_infers_variable("", "POINT.name|", "POINT = Struct.new(:a)")

  def test_constant_with_members_is_a_class
    assert_infers_variable("Class<Thing::Point>", "Point.name|", "Point = Struct.new(:a)\nclass Point::Origin; end")
  end

  def test_instance_variable_assigned_in_another_file
    Dir.mktmpdir do |dir|
      path = File.join(dir, "base.rb")
      File.write(path, <<~RUBY)
        class Base
          # @param user [User]
          def initialize(user)
            @user = user
          end
        end
      RUBY
      assert_infers_source("User", "class Child < Base\n  def go = @user.name|\nend", files: [path])
    end
  end

  # @overload
  def test_overload_by_type
    assert_infers("Address", "x.lookup(:a).name|")
    assert_infers("Admin", "x.lookup(1).name|")
  end
  def test_overload_by_count = assert_infers("Array<Address>", "x.lookup(:a, 2).name|")
  def test_overload_by_block = assert_infers("Integer", "x.lookup { |a| a }.name|")
  def test_overload_yieldparam = assert_infers("User", "x.lookup { |a| a.name| }")
  def test_overload_with_unknown_argument_uses_first = assert_infers("Address", "x.lookup(foo).name|")
  def test_no_matching_overload_uses_general_return = assert_infers("String", "x.lookup(1, 2, 3).name|")
  def test_params_from_overloads
    assert_infers_source("User, Address", <<~RUBY)
      class Service
        # @overload call(x)
        #   @param x [User]
        # @overload call(x)
        #   @param x [Address]
        def call(x) = x.name|
      end
    RUBY
  end

  # Core and standard library
  def test_core_return = assert_infers("String", "x.address.city.upcase.name|")
  def test_core_return_through_local = assert_infers("Integer", "a = x.address.city.length\na.name|")
  def test_core_self_return = assert_infers("Address", "x.address.freeze.name|")
  def test_core_boolean = assert_infers("TrueClass, FalseClass", "x.friends.empty?.name|")
  def test_core_singleton_method = assert_infers("String", "File.read('a').name|")
  def test_class_name = assert_infers("String", "x.class.name.name|")
  def test_class_methods_without_own_singleton = assert_infers("String", "Address.inspect.name|")
  def test_undocumented_override_inherits_core_type = assert_infers("String", "x.to_s.name|")
  def test_undocumented_method_named_like_private_core_method
    assert_infers("", "x.select.name|")
    assert_infers("", "x.open.name|")
  end

  def test_core_new = assert_infers("Array", "Array.new.name|")
  def test_attribute_write = assert_infers("Address", "a = (x.foo = Address.new)\na.name|")

  # Type parameters
  def test_element = assert_infers("User", "x.friends.first.name|")
  def test_array_overload_by_arity = assert_infers("Array<User>", "x.friends.first(2).name|")
  def test_index = assert_infers("User", "x.friends[0].name|")
  def test_index_overload_by_type = assert_infers("Array<User>", "x.friends[0..1].name|")
  def test_hash_index = assert_infers("Address", "x.places[:home].name|")
  def test_hash_fetch = assert_infers("Address", "x.places.fetch(:home).name|")
  def test_hash_fetch_default = assert_infers("Address, User", "x.places.fetch(:home, x).name|")
  def test_hash_values = assert_infers("Address", "x.places.values.last.name|")
  def test_tuple_index = assert_infers("Integer", "x.pair[1].name|")
  def test_tuple_last = assert_infers("Integer", "x.pair.last.name|")
  def test_tuple_first = assert_infers("Address", "x.pair.first.name|")
  def test_yard_array_with_several_types = assert_infers("Address, User", "x.mixed.first.name|")
  def test_array_literal = assert_infers("Address", "[x.address].sample.name|")
  def test_array_literal_index = assert_infers("Address", "[x, x.address][1].name|")
  def test_hash_literal = assert_infers("Address", "a = { a: x.address }\na[:a].name|")
  def test_empty_array_literal = assert_infers("", "[].first.name|")
  def test_range = assert_infers("Integer", "(1..3).first.name|")
  def test_compact_flatten_and_sort = assert_infers("User", "x.friends.compact.sort.reverse.first.name|")
  def test_concatenation = assert_infers("Array<User|Address>", "(x.friends + [x.address]).name|")

  def test_shared_subexpressions_stay_fast
    body = (1..30).map { |i| "a#{i} = [a#{i - 1}.first, a#{i - 1}.first].first" }.join("\n")
    started = Process.clock_gettime(Process::CLOCK_MONOTONIC)
    assert_infers("", "a0 = x\n#{body}\na30.name|")
    assert_operator Process.clock_gettime(Process::CLOCK_MONOTONIC) - started, :<, 5
  end

  # Block parameters
  def test_each = assert_infers("User", "x.friends.each { |f| f.name| }")
  def test_each_do = assert_infers("Address", "x.friends.each do |f|\n  a = f.address\n  a.name|\nend")
  def test_each_with_index = assert_infers("Integer", "x.friends.each_with_index { |f, i| i.name| }")
  def test_hash_each_key = assert_infers("Symbol", "x.places.each { |k, v| k.name| }")
  def test_hash_each_value = assert_infers("Address", "x.places.each { |k, v| v.name| }")
  def test_hash_each_pair = assert_infers("Array(Symbol, Address)", "x.places.each { |pair| pair.name| }")
  def test_trailing_comma = assert_infers("Symbol", "x.places.each { |k,| k.name| }")
  def test_nested_destructuring
    assert_infers("Address", "x.places.each_with_index { |(k, v), i| v.name| }")
  end
  def test_splat_block_parameter = assert_infers("Array<Address>", "x.places.each { |k, *rest| rest.name| }")
  def test_destructuring_block_parameter = assert_infers("User", "[x.friends].each { |a, b| b.name| }")
  def test_each_with_object = assert_infers("Hash", "x.friends.each_with_object({}) { |f, memo| memo.name| }")
  def test_numbered_parameter = assert_infers("User", "x.friends.each { _1.name| }")
  def test_numbered_parameters = assert_infers("Address", "x.places.each { [_1, _2.name|] }")
  def test_it = assert_infers("User", "x.friends.each { it.name| }")
  def test_nested_blocks_with_parameters
    assert_infers("User", "x.friends.each { |f| f.friends.each { |g| [f, g.name|] } }")
    assert_infers("User", "x.friends.each { |f| f.places.each { |k, v| f.name| } }")
  end
  def test_block_parameter_reassigned = assert_infers("Address", "x.friends.each { |f| f = f.address; f.name| }")
  def test_tap = assert_infers("User", "x.tap { |y| y.name| }")
  def test_yieldparam = assert_infers("Address", "x.visit { |place, count| place.name| }")
  def test_second_yieldparam = assert_infers("Integer", "x.visit { |place, count| count.name| }")
  def test_enumerable_class = assert_infers("User", "Team.new.select { |member| member.name| }")
  def test_enumerable_class_result = assert_infers("User", "Team.new.first.name|")
  def test_undocumented_yield = assert_infers("", "x.undocumented { |a| a.name| }")
  def test_unknown_receiver = assert_infers("", "y.each { |a| a.name| }")

  # Results of blocks
  def test_map = assert_infers("Array<Address>", "x.friends.map { |f| f.address }.name|")
  def test_map_element = assert_infers("Address", "x.friends.map { |f| f.address }.first.name|")
  def test_map_with_symbol = assert_infers("Address", "x.friends.map(&:address).first.name|")
  def test_map_with_block_variable = assert_infers("Address", "x.friends.map { |f| a = f.address; a }.first.name|")
  def test_flat_map = assert_infers("User", "x.friends.flat_map { |f| f.friends }.first.name|")
  def test_flat_map_without_arrays = assert_infers("Address", "x.friends.flat_map(&:address).first.name|")
  def test_group_by = assert_infers("Hash{Address => Array<User>}", "x.friends.group_by(&:address).name|")
  def test_to_h = assert_infers("Address", "x.friends.to_h { |f| [f, f.address] }.values.first.name|")
  def test_transform_values = assert_infers("Hash{Symbol => String}", "x.places.transform_values(&:city).name|")
  def test_then = assert_infers("Address", "x.then { |y| y.address }.name|")
  def test_select_keeps_type = assert_infers("Array<User>", "x.friends.select(&:admin?).name|")
  def test_each_returns_self = assert_infers("Array<User>", "x.friends.each { |f| f }.name|")
  def test_chained_blocks
    assert_infers("String", "x.friends.map(&:address).reject { |a| a }.each { |a| a.city.name| }")
  end
  def test_enumerator = assert_infers("Integer", "x.friends.each.with_index { |f, i| i.name| }")
  def test_map_with_index = assert_infers("User", "x.friends.map.with_index { |f, i| f.name| }")

  def test_deeply_nested_blocks_stay_fast
    body = "x.friends.map { |a0| " + (1..12).map { |i| "a#{i - 1}.friends.map { |a#{i}| " }.join + "a12.name|" + " }" * 13
    started = Process.clock_gettime(Process::CLOCK_MONOTONIC)
    assert_infers("User", body)
    assert_operator Process.clock_gettime(Process::CLOCK_MONOTONIC) - started, :<, 5
  end

  def test_block_reads_outer_variable = assert_infers("User", "foo { x.name| }")
  def test_nested_blocks = assert_infers("Address", "a = x.address\nfoo { bar { a.name| } }")
  def test_block_parameter_shadows = assert_infers("", "foo { |x| x.name| }")
  def test_assignment_inside_block = assert_infers("Address", "foo { a = x.address; a.name| }")
  def test_block_assigns_outer_variable = assert_infers("Address", "a = 1\nfoo { a = x.address }\na.name|")
  def test_sibling_block_variables_are_separate = assert_infers("", "foo { a = x }\nfoo { |a| a.name| }")

  def test_singleton_method_params
    assert_infers_source("Address", <<~RUBY)
      class Service
        # @param x [User]
        def self.call(x)
          x.address.name|
        end
      end
    RUBY
  end

  def test_names_resolve_from_the_documented_method
    assert_infers_source("Outer::Inner", <<~RUBY)
      module Outer
        class Inner; end
        class Factory
          # @return [Inner]
          def build; end
        end
      end
      Outer::Factory.new.build.name|
    RUBY
  end

  # Each of these spellings appears only in the comment
  def test_names_not_written_anywhere_in_code
    ["Outer::Middle::Inner", "Middle::Inner", "Inner", "::Outer::Middle::Inner", "Outer::Middle::Other::Inner"].each do |name|
      assert_infers_source("Outer::Middle::Inner", <<~RUBY)
        module Outer
          class Middle
            class Inner; end
            class Other < Middle; end

            # @return [#{name}]
            def build; end

            def call
              build.name|
            end
          end
        end
      RUBY
    end
  end

  def test_qualified_name_does_not_find_top_level_constant
    assert_infers_source("", <<~RUBY)
      class Service
        # @return [Service::String]
        def build; end

        def call = build.name|
      end
    RUBY
  end

  def test_name_falls_back_to_outer_scope
    assert_infers_source("Lib::User::Card", <<~RUBY)
      module Lib
        class User
          class Card; end
        end
        module Views
          class User; end
          # @return [User::Card]
          def self.build; end
        end
      end
      Lib::Views.build.name|
    RUBY
  end

  def test_constant_alias
    assert_infers_source("User", "Person = User\nPerson.new.name|")
  end

  private

  def assert_infers(expected, body)
    assert_infers_source(expected, <<~RUBY)
      class Service
        # @return [Address]
        def helper; end

        # @param x [User]
        def call(x, y, opt = Address.new, *rest)
          #{body}
        end
      end
    RUBY
  end

  def assert_infers_variable(expected, body, members, comment = "")
    assert_infers_source(expected, "class Thing\n#{comment}\n#{members}\ndef call\n#{body}\nend\nend\n")
  end

  # @param source [String] `|` directly after `name` marks the call whose receiver is inferred
  def assert_infers_source(expected, source, files: [])
    position = source.index("name|")
    source = source.sub("name|", "name")
    graph = Rubydex::Graph.new
    graph.index_all([RBS_CORE, *files])
    graph.index_source("file:///models.rb", MODELS, "ruby")
    graph.index_source("file:///test.rb", source, "ruby")
    graph.resolve

    result = Prism.parse(source)
    context = RubyLsp::RubyDocument.locate(
      result.value,
      position,
      code_units_cache: result.code_units_cache(Encoding::UTF_32LE),
      node_types: [Prism::CallNode],
    )
    engine = RubyLspYard::Engine.new(graph)
    self_name = RubyLsp::TypeInferrer.new(graph).infer_self_type(context).name
    scope = RubyLspYard::Scope.new(
      context.nesting, engine.type_named(self_name), context.instance_variable_get(:@nesting_nodes)
    )
    assert_equal expected, engine.infer(context.node.receiver, scope).map(&:to_s).join(", ")
  end
end
