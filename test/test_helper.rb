# frozen_string_literal: true

$LOAD_PATH.unshift(File.expand_path("../lib", __dir__))

require "ruby_lsp/internal"
require "ruby_lsp/test_helper"
require "ruby_lsp/ruby_lsp_yard/addon"
require "minitest/autorun"
require "minitest/mock"
require "tmpdir"

RBS_CORE = File.join(Gem::Specification.find_by_name("rbs").full_gem_path, "core")
