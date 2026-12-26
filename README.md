# ruby-lsp-yard

> [!WARNING]
> This plugin is in a very early stage of development. The code is 100% AI-generated and has not yet been human-reviewed, or exercised on any large, mature Ruby codebases for functionality or performance.

A [Ruby LSP](https://github.com/Shopify/ruby-lsp) add-on that infers types from YARD documentation. It improves
completion, hover, go to definition, signature help and references for method calls:

```ruby
# @param person [User]
def ship(person)
  place = person.address # User#address has `@return [Address]`
  place.                 # completes the methods of Address
end
```

## Usage

Needs `ruby-lsp` 0.27.0.beta5 or a later 0.27 version. Add the gem to your project's Gemfile and restart the server:

```ruby
gem "ruby-lsp-yard", require: false, group: :development
```

## What it understands

- `@param`, `@return` and `@overload`, including unions, `self`, `Boolean`, `Class<Foo>` and docs inherited from ancestors
- Core and standard library methods, using the signatures in the `rbs` gem
- Type parameters: `Array<Foo>`, `Hash{Symbol => Foo}`, `Array(Foo, Bar)` and array and hash literals
- Block parameters, from `@yieldparam` or core signatures, and the results of blocks: `users.map(&:address).first`
- Method chains, `.new`, `||`, `&&`, `if` and ternary expressions
- Local variables, including inside blocks, destructuring, and parameter default values
- Instance, class and global variables and constants, from their documentation or else everything assigned to them
- `# @type [Foo]` above an assignment, or `# @type name [Foo]` to say which variable is meant

Hovering a variable or parameter shows its inferred type. When the add-on finds nothing, Ruby LSP's own heuristics apply.

## Not supported yet

- Flow-sensitive typing: the closest assignment above the cursor wins, whichever branch it is in
- Showing every member of a union: one with the method being called is used, or else the first

## Development

Run `bundle exec rake test`. All use of Ruby LSP internals is in `lib/ruby_lsp_yard/inferrer_patch.rb`.
