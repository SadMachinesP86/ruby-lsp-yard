# frozen_string_literal: true

require_relative "lib/ruby_lsp_yard/version"

Gem::Specification.new do |spec|
  spec.name = "ruby-lsp-yard"
  spec.version = RubyLspYard::VERSION
  spec.authors = ["Derek"]
  spec.summary = "Type inference from YARD documentation for the Ruby LSP"
  spec.files = Dir["lib/**/*.rb", "README.md"]
  spec.homepage = "https://github.com/SadMachinesP86/ruby-lsp-yard"
  spec.license = "MIT"
  spec.required_ruby_version = ">= 3.1"

  # ruby-lsp is not listed because it manages its own version; the add-on checks compatibility when it loads
  spec.add_dependency "rbs", ">= 3.10", "< 5"
  spec.add_dependency "yard", "~> 0.9.37"
end
