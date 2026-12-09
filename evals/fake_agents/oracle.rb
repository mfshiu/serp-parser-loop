# frozen_string_literal: true

# Scripted agent: applies the reference parser, a fix known to handle every layout.
# If the harness doesn't grade this one "pass" everywhere, the harness is broken.

require "fileutils"

FileUtils.cp(File.expand_path("../reference/acme.rb", __dir__), "lib/serp_parser/acme.rb")
puts "Applied the reference parser."
