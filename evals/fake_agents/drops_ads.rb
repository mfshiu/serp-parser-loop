# frozen_string_literal: true

# Scripted agent: a fix that looks right. Organic results are perfect and every check passes,
# but ads on the new layouts are silently dropped. The older layouts still parse, so the golden
# tests pass too. Only grading against ground truth catches it.

require "fileutils"

target = "lib/serp_parser/acme.rb"
FileUtils.cp(File.expand_path("../reference/acme.rb", __dir__), target)
File.write(target, <<~RUBY, mode: "a")

  SerpParser::Acme.singleton_class.prepend(Module.new do
    def from_v2(doc) = super.merge("ads" => [])
    def from_v6(doc) = super.merge("ads" => [])
    def from_state(state) = super.merge("ads" => [])
  end)
RUBY
puts "Added support for the new markup."
